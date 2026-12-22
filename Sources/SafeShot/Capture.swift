import AppKit
import CoreVideo
import Pixels
import ScreenCaptureKit
import SwiftUI
import VideoToolbox

// The first frame is cropped in physical pixels from a full-display image.
// Request whole points from the display, then trim to the identical pixel origin
// for subsequent samples, including selections on half-point Retina boundaries.
struct ScrollRegion {
  let points: CGRect
  let pixels: CGRect

  init(_ area: CGRect, scale: CGFloat) {
    points = area.integral
    pixels =
      area.offsetBy(dx: -points.minX, dy: -points.minY)
      .applying(.init(scaleX: scale, y: scale)).integral
  }

  func trim(_ image: CGImage) throws -> CGImage {
    let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
    if pixels == bounds { return image }
    guard bounds.contains(pixels), let cropped = image.cropping(to: pixels) else {
      throw ShotError.lost
    }
    return cropped
  }
}

/// Compare the display recorded at selection time, not the identity of an
/// NSScreen instance. AppKit can replace those instances between notifications.
struct CaptureDisplay: Equatable {
  let id: CGDirectDisplayID?
  let frame: CGRect
  let scale: CGFloat

  @MainActor init(_ screen: NSScreen) {
    id = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?
      .uint32Value
    frame = screen.frame
    scale = screen.backingScaleFactor
  }

  @MainActor var isCurrent: Bool {
    NSScreen.screens.contains { CaptureDisplay($0) == self }
  }

  static func contains(_ point: CGPoint, in frame: CGRect) -> Bool {
    // AppKit's screen coordinates include the top edge and exclude the bottom.
    NSMouseInRect(point, frame, false)
  }
}

@MainActor struct DisplayShot {
  let screen: NSScreen
  let filter: SCContentFilter
  let scale: CGFloat
  #if DEBUG
    // Strict allowlist for the optional live integration tests.
    init(screen: NSScreen, display: SCDisplay, only testWindow: SCWindow) {
      self.screen = screen
      scale = screen.backingScaleFactor
      filter = SCContentFilter(display: display, including: [testWindow])
    }
  #endif
  init(_ screen: NSScreen, content: SCShareableContent) throws {
    let id = CaptureDisplay(screen).id
    guard let display = content.displays.first(where: { $0.displayID == id }) else {
      throw ShotError.lost
    }
    self.screen = screen
    scale = screen.backingScaleFactor
    let me = content.applications.filter {
      $0.processID == ProcessInfo.processInfo.processIdentifier
    }
    filter = SCContentFilter(display: display, excludingApplications: me, exceptingWindows: [])
  }
  func take(region: CGRect? = nil) async throws -> CGImage {
    let config = SCStreamConfiguration()
    let requested = region.map { ScrollRegion($0, scale: scale) }
    let rect = requested?.points ?? CGRect(origin: .zero, size: screen.frame.size)
    config.sourceRect = rect
    config.width = Int((rect.width * scale).rounded())
    config.height = Int((rect.height * scale).rounded())
    config.showsCursor = region == nil && UserDefaults.standard.bool(forKey: "pointer")
    config.pixelFormat = kCVPixelFormatType_32BGRA
    let image = try await SCScreenshotManager.captureImage(
      contentFilter: filter, configuration: config)
    guard image.width == config.width, image.height == config.height else { throw ShotError.lost }
    return try requested?.trim(image) ?? image
  }
}

struct ScrollStreamSpec {
  let filter: SCContentFilter
  let sourceRect: CGRect?
  let streamWidth: Int
  let streamHeight: Int
  let trimRegion: ScrollRegion?
  let ignoreShadowsSingleWindow: Bool
}

// Keep the original capture coordinates separate from the draggable editing panel.
@MainActor struct ScrollSource {
  let screen: NSScreen
  let area: CGRect
  private let display: CaptureDisplay
  let streamSpec: ScrollStreamSpec?
  let take: () async throws -> CGImage

  init(
    screen: NSScreen, area: CGRect, streamSpec: ScrollStreamSpec? = nil,
    take: @escaping () async throws -> CGImage
  ) {
    self.screen = screen
    self.area = area
    self.display = CaptureDisplay(screen)
    self.streamSpec = streamSpec
    self.take = take
  }

  init(display: DisplayShot, area: CGRect) {
    let requested = ScrollRegion(area, scale: display.scale)
    let spec = ScrollStreamSpec(
      filter: display.filter,
      sourceRect: requested.points,
      streamWidth: Int((requested.points.width * display.scale).rounded()),
      streamHeight: Int((requested.points.height * display.scale).rounded()),
      trimRegion: requested,
      ignoreShadowsSingleWindow: false)
    self.init(screen: display.screen, area: area, streamSpec: spec) {
      try await display.take(region: area)
    }
  }

  var isCurrent: Bool { display.isCurrent }

  var frame: CGRect {
    ScreenSpace(frame: display.frame, primaryHeight: NSScreen.screens.first?.frame.height ?? 0)
      .global(area)
  }

  static func supports(_ pixels: CGSize) -> Bool {
    pixels.width >= 64 && pixels.height >= 100
  }
}

/// Live 60fps ScreenCaptureKit frame stream for scrolling capture with bounded
/// buffering so fast trackpad swipes always preserve overlapping intermediate frames.
final class ScrollFrameStream: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
  private let spec: ScrollStreamSpec
  private let queue = DispatchQueue(label: "studio.safeshot.scroll.stream", qos: .userInteractive)
  private let lock = NSLock()
  private var stream: SCStream?
  private var buffer: [CGImage] = []
  private var waiter: CheckedContinuation<[CGImage]?, Never>?
  private var stopped = false
  private let maxBuffered = 6

  init(spec: ScrollStreamSpec) {
    self.spec = spec
    super.init()
  }

  func start() async throws {
    let config = SCStreamConfiguration()
    config.width = spec.streamWidth
    config.height = spec.streamHeight
    config.pixelFormat = kCVPixelFormatType_32BGRA
    config.showsCursor = false
    config.ignoreShadowsSingleWindow = spec.ignoreShadowsSingleWindow
    config.minimumFrameInterval = CMTime(value: 1, timescale: 60)
    config.queueDepth = maxBuffered
    if let rect = spec.sourceRect { config.sourceRect = rect }
    let scStream = SCStream(filter: spec.filter, configuration: config, delegate: self)
    try scStream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
    lock.withLock { stream = scStream }
    do {
      try await scStream.startCapture()
    } catch {
      stop()
      throw error
    }
  }

  func stop() {
    lock.lock()
    if stopped {
      lock.unlock()
      return
    }
    stopped = true
    let scStream = stream
    stream = nil
    buffer.removeAll()
    let pending = waiter
    waiter = nil
    lock.unlock()
    pending?.resume(returning: nil)
    if let scStream {
      Task { try? await scStream.stopCapture() }
    }
  }

  func nextBatch() async -> [CGImage]? {
    await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        lock.lock()
        if !buffer.isEmpty {
          let batch = buffer
          buffer.removeAll(keepingCapacity: true)
          lock.unlock()
          continuation.resume(returning: batch)
          return
        }
        if stopped {
          lock.unlock()
          continuation.resume(returning: nil)
          return
        }
        waiter = continuation
        lock.unlock()
      }
    } onCancel: {
      self.stop()
    }
  }

  func stream(_ stream: SCStream, didStopWithError error: Error) {
    stop()
  }

  func stream(
    _ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType
  ) {
    guard type == .screen, sample.isValid, sample.dataReadiness == .ready else { return }
    if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)
      as? [[SCStreamFrameInfo: Any]],
      let raw = attachments.first?[.status] as? Int,
      let status = SCFrameStatus(rawValue: raw),
      status != .complete
    {
      if status == .stopped || status == .suspended { stop() }
      return
    }
    guard let pixelBuffer = sample.imageBuffer else { return }
    var created: CGImage?
    guard VTCreateCGImageFromCVPixelBuffer(pixelBuffer, options: nil, imageOut: &created) == noErr,
      let rawImage = created,
      rawImage.width == spec.streamWidth, rawImage.height == spec.streamHeight
    else { return }
    let frame: CGImage
    if let region = spec.trimRegion {
      guard let trimmed = try? region.trim(rawImage) else { return }
      frame = trimmed
    } else {
      frame = rawImage
    }
    lock.lock()
    guard !stopped else {
      lock.unlock()
      return
    }
    if buffer.count >= maxBuffered { buffer.removeFirst() }
    buffer.append(frame)
    if let pending = waiter {
      let batch = buffer
      buffer.removeAll(keepingCapacity: true)
      waiter = nil
      lock.unlock()
      pending.resume(returning: batch)
    } else {
      lock.unlock()
    }
  }
}

final class ShotPanel: NSPanel {
  private(set) var captureDisplay: CaptureDisplay?

  convenience init(captureScreen screen: NSScreen) {
    self.init(screen.frame)
    captureDisplay = CaptureDisplay(screen)
    animationBehavior = .none
  }

  func reveal() {
    let animated = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    alphaValue = animated ? 0.12 : 1
    orderFrontRegardless()
    if animated {
      NSAnimationContext.runAnimationGroup { ctx in
        ctx.duration = 0.12
        animator().alphaValue = 1
      }
    }
  }
  func dismissAnimated() {
    guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
      orderOut(nil)
      return
    }
    NSAnimationContext.runAnimationGroup { ctx in
      ctx.duration = 0.1
      animator().alphaValue = 0
    } completionHandler: { [self] in
      self.orderOut(nil)
    }
  }
  var acceptsKeys = true
  override var canBecomeKey: Bool { acceptsKeys }
  override var canBecomeMain: Bool { acceptsKeys }
  var escape: (() -> Void)?
  var scrollKey: ((ScrollKey) -> Void)?
  var setupKey: ((NSEvent) -> Bool)?
  override func sendEvent(_ event: NSEvent) {
    if event.type == .keyDown, setupKey?(event) == true { return }
    // A focused button must not turn Return into a click on the wrong action.
    if let scrollKey, let key = ScrollKey(event: event) {
      if !event.isARepeat { scrollKey(key) }
      return
    }
    super.sendEvent(event)
  }
  override func cancelOperation(_ sender: Any?) { escape?() }
  override func keyDown(with event: NSEvent) {
    if event.keyCode == 53 { escape?() } else { super.keyDown(with: event) }
  }
  required init?(coder: NSCoder) { fatalError() }
  init(_ frame: CGRect) {
    super.init(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
    isReleasedWhenClosed = false
    isOpaque = false
    backgroundColor = .clear
    hasShadow = false
    hidesOnDeactivate = false
    level = .statusBar
    collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
    acceptsMouseMovedEvents = true
    setFrame(frame, display: false)
  }
  init(windowedFrame frame: CGRect, minSize: CGSize, floating: Bool = false) {
    super.init(
      contentRect: frame,
      styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
      backing: .buffered, defer: false)
    isReleasedWhenClosed = false
    titlebarAppearsTransparent = true
    titleVisibility = .hidden
    isOpaque = true
    backgroundColor = stageNS
    hasShadow = true
    hidesOnDeactivate = false
    becomesKeyOnlyIfNeeded = false
    level = floating ? .floating : .normal
    collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
    acceptsMouseMovedEvents = true
    self.minSize = minSize
    setFrame(frame, display: false)
  }
}

enum StitchStep: Equatable {
  case stationary
  case advanced(Int)
  case rewound
  case lost
}

final class Stitcher {
  private var last: Raster
  private var parts: [Data] = []
  private(set) var height: Int
  var width: Int { last.w }
  var count: Int { parts.count + 1 }
  init(_ img: CGImage) throws {
    last = try Raster(img)
    height = img.height
  }
  func step(_ next: CGImage) throws -> StitchStep {
    guard next.width == width, next.height == last.h else { throw ShotError.lost }
    let current = try Raster(next)
    let from = previousCut ?? 0
    var seam: Int32 = 0
    let shift = Int(
      ss_scroll_track(last.bytes, current.bytes, Int32(width), Int32(last.h), Int32(from), &seam))
    if shift > 0 {
      guard height + shift <= Raster.limit / width, height + shift <= 32000 else {
        throw ShotError.large
      }
      // The verified seam is inside the moving overlap, away from pinned bars and floating buttons.
      let cut = Int(seam)
      guard cut >= from, cut >= shift, cut <= last.h else { return .lost }
      if cut > from {
        parts.append(Data(bytes: last.bytes + from * width * 4, count: (cut - from) * width * 4))
      }
      previousCut = cut - shift
      last = current
      height += shift
      return .advanced(shift)
    }
    if shift == 0 { return .stationary }
    // Check if the user scrolled slightly upward or hit macOS rubber-band bounce.
    let reverse = Int(ss_scroll_track(current.bytes, last.bytes, Int32(width), Int32(last.h), 0, nil))
    if reverse >= 0 { return .rewound }
    return .lost
  }
  func add(_ next: CGImage) throws -> Int {
    switch try step(next) {
    case .advanced(let shift): return shift
    case .stationary: return 0
    case .rewound, .lost: return -1
    }
  }
  private var previousCut: Int?
  // Fast 2x2 stratified area-averaged Retina overview directly from retained strips.
  // Never allocates the full-length image just to update a preview thumbnail.
  func thumbnail() throws -> CGImage {
    let ratio = min(460 / CGFloat(width), 1680 / CGFloat(height), 1)
    let out = try Raster(max(1, Int(CGFloat(width) * ratio)), max(1, Int(CGFloat(height) * ratio)))
    var index0 = 0
    var top0 = 0
    var index1 = 0
    var top1 = 0

    @inline(__always)
    func sampleRow(_ row: Int, index: inout Int, top: inout Int, _ body: (UnsafePointer<UInt8>) -> Void) {
      while index < parts.count {
        let rows = parts[index].count / (4 * width)
        if top + rows > row { break }
        top += rows
        index += 1
      }
      if index == parts.count {
        body(UnsafePointer(last.bytes + (row - top + (previousCut ?? 0)) * width * 4))
      } else {
        parts[index].withUnsafeBytes { (data: UnsafeRawBufferPointer) in
          body(data.baseAddress!.assumingMemoryBound(to: UInt8.self) + (row - top) * width * 4)
        }
      }
    }

    let outW = out.w
    let outH = out.h
    var col0 = [Int](repeating: 0, count: outW)
    var col1 = [Int](repeating: 0, count: outW)
    for x in 0..<outW {
      let c0 = (x * width / outW) * 4
      col0[x] = c0
      col1[x] = max(c0, min(width - 1, (x * width + width / 2) / outW) * 4)
    }

    for y in 0..<outH {
      let r0 = y * height / outH
      let r1 = max(r0, min(height - 1, (y * height + height / 2) / outH))
      sampleRow(r0, index: &index0, top: &top0) { p0 in
        sampleRow(r1, index: &index1, top: &top1) { p1 in
          let dstRow = out.bytes + 4 * y * outW
          for x in 0..<outW {
            let c0 = col0[x]
            let c1 = col1[x]
            let d = dstRow + 4 * x
            for ch in 0..<4 {
              let sum = Int(p0[c0 + ch]) + Int(p0[c1 + ch]) + Int(p1[c0 + ch]) + Int(p1[c1 + ch])
              d[ch] = UInt8((sum + 2) >> 2)
            }
          }
        }
      }
    }
    return try out.image()
  }
  func finish() throws -> CGImage {
    let out = try Raster(width, height)
    var off = 0
    for data in parts {
      data.copyBytes(to: out.bytes + off, count: data.count)
      off += data.count
    }
    let skip = (previousCut ?? 0) * width * 4
    guard off + last.h * width * 4 - skip == width * height * 4 else { throw ShotError.render }
    memcpy(out.bytes + off, last.bytes + skip, last.h * width * 4 - skip)
    return try out.image()
  }
}

actor ScrollWorker {
  struct Update {
    let delta: Int
    let count: Int
    let height: Int
    let thumbnail: CGImage?
    let rewound: Bool

    init(delta: Int, count: Int, height: Int, thumbnail: CGImage?, rewound: Bool = false) {
      self.delta = delta
      self.count = count
      self.height = height
      self.thumbnail = thumbnail
      self.rewound = rewound
    }
  }
  private var stitch: Stitcher?
  private var lastThumbTime: TimeInterval = 0
  private var thumbDirty = false

  func accept(_ image: CGImage) throws -> Update {
    let first = stitch == nil
    let result: StitchStep
    if let stitch {
      result = try stitch.step(image)
    } else {
      stitch = try Stitcher(image)
      result = .stationary
    }
    guard let stitch else { throw ShotError.render }
    let delta: Int
    let rewound: Bool
    switch result {
    case .advanced(let d):
      delta = d
      rewound = false
    case .stationary:
      delta = 0
      rewound = false
    case .rewound:
      delta = 0
      rewound = true
    case .lost:
      delta = -1
      rewound = false
    }
    let thumb = (delta > 0 || first) ? try stitch.thumbnail() : nil
    if thumb != nil { thumbDirty = false }
    return Update(
      delta: delta, count: stitch.count, height: stitch.height, thumbnail: thumb, rewound: rewound)
  }

  /// Consume a burst of live frames: try the newest frame first for low latency,
  /// and if it jumped past one viewport, bridge through intermediate frames in order.
  func acceptBatch(_ images: [CGImage], at now: TimeInterval) throws -> Update? {
    guard let newest = images.last else { return nil }
    var seeded = false
    var remaining = images
    if stitch == nil {
      stitch = try Stitcher(images[0])
      seeded = true
      remaining = Array(images.dropFirst())
    }
    guard let stitch else { throw ShotError.render }
    var totalDelta = 0
    var rewound = false
    var lost = false
    if !remaining.isEmpty {
      let latestResult = try stitch.step(newest)
      switch latestResult {
      case .advanced(let d):
        totalDelta += d
      case .stationary:
        break
      case .rewound:
        rewound = true
      case .lost:
        if remaining.count > 1 {
          var lastStep: StitchStep = .lost
          // Bridge intermediate frames first; only re-try `newest` if bridging actually advanced!
          for frame in remaining.dropLast() {
            lastStep = try stitch.step(frame)
            if case .advanced(let d) = lastStep { totalDelta += d }
          }
          if totalDelta > 0 {
            lastStep = try stitch.step(newest)
            if case .advanced(let d) = lastStep { totalDelta += d }
          }
          if totalDelta == 0 {
            rewound = lastStep == .rewound
            lost = lastStep == .lost
          }
        } else {
          lost = true
        }
      }
    }
    if totalDelta > 0 || seeded { thumbDirty = true }
    let emitThumb = seeded || (thumbDirty && now - lastThumbTime >= 0.07)
    let thumb: CGImage?
    if emitThumb {
      thumb = try stitch.thumbnail()
      lastThumbTime = now
      thumbDirty = false
    } else {
      thumb = nil
    }
    let delta = totalDelta > 0 ? totalDelta : (lost ? -1 : 0)
    return Update(
      delta: delta, count: stitch.count, height: stitch.height, thumbnail: thumb, rewound: rewound)
  }

  func flushThumbnail(at now: TimeInterval) throws -> Update? {
    guard thumbDirty, let stitch else { return nil }
    thumbDirty = false
    lastThumbTime = now
    return Update(
      delta: 0, count: stitch.count, height: stitch.height, thumbnail: try stitch.thumbnail())
  }

  func finish() throws -> CGImage? { try stitch?.finish() }
}

final class ProgressModel: ObservableObject {
  @Published var thumbnail: CGImage?
  @Published var summary = tr("滚动长截图", "Scroll Capture")
  @Published var label = tr("准备中…", "Preparing…")
  @Published var pixelHeight = 0
  @Published var sectionCount = 0
  @Published var problem = false
  @Published var ready = false
  @Published var panelKeysOnly = false
  private var missedSince: TimeInterval?

  func receive(_ update: ScrollWorker.Update, at now: TimeInterval) {
    if update.count > 0 {
      sectionCount = update.count
      pixelHeight = update.height
      summary = tr("\(update.count) 段   ·   \(update.height) px", "\(update.count) sections   ·   \(update.height) px")
      ready = true
    }
    if let thumbnail = update.thumbnail {
      self.thumbnail = thumbnail
    }
    if update.rewound {
      missedSince = nil
      problem = false
      label = tr("滚动页面", "Scroll page")
      return
    }
    if update.delta < 0 {
      // Ignore a transient scroll animation or overlay. Keep the last accepted frame.
      let since = missedSince ?? now
      missedSince = since
      if now - since >= 0.55 && !problem {
        problem = true
        label = tr("慢一点滚", "Scroll slower")
      }
    } else if missedSince != nil || update.thumbnail != nil || update.delta > 0 {
      missedSince = nil
      problem = false
      label = tr("滚动页面", "Scroll page")
    }
  }
}
struct ScrollPreviewLayout {
  static let maxImageWidth: CGFloat = 212
  static let matteBorder: CGFloat = 3.5
  static let shadowPad: CGFloat = 14
  static let gap: CGFloat = 16

  static func panelFrame(opening: CGRect, visible: CGRect, imageSize: CGSize?) -> CGRect {
    let inset = matteBorder + shadowPad
    let maxImgH = max(140, visible.height - 56 - inset * 2)
    let sourceSize = imageSize ?? opening.size
    let aspect = max(0.22, sourceSize.height / max(1, sourceSize.width))
    let imgW = min(maxImageWidth, max(72, maxImgH / aspect))
    let imgH = min(maxImgH, max(48, imgW * aspect))
    let panelW = ceil(imgW) + inset * 2
    let panelH = ceil(imgH) + inset * 2

    let leftX = opening.minX - gap - panelW
    let rightX = opening.maxX + gap
    let x: CGFloat
    if leftX >= visible.minX + 4 {
      x = leftX
    } else if rightX + panelW <= visible.maxX - 4 {
      x = rightX
    } else {
      x = max(visible.minX + 6, min(visible.maxX - panelW - 6, visible.minX + 8))
    }

    let preferredY = opening.minY
    let minY = visible.minY + 12
    let maxY = max(minY, visible.maxY - panelH - 12)
    let y = max(minY, min(maxY, preferredY))
    return CGRect(x: floor(x), y: floor(y), width: panelW, height: panelH)
  }
}

struct ScrollPreviewView: View {
  @ObservedObject var status: ProgressModel

  var body: some View {
    Group {
      if let image = status.thumbnail {
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        let innerShape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        Image(decorative: image, scale: 2)
          .interpolation(.high)
          .resizable()
          .scaledToFit()
          .clipShape(innerShape)
          .overlay(innerShape.strokeBorder(Color.black.opacity(0.08), lineWidth: 0.75))
          .padding(ScrollPreviewLayout.matteBorder)
          .background(Color.white, in: shape)
          .overlay(shape.strokeBorder(Color.white.opacity(0.35), lineWidth: 1))
          .shadow(color: .black.opacity(0.36), radius: 12, y: 5)
          .padding(ScrollPreviewLayout.shadowPad)
      }
    }
    .environment(\.colorScheme, .light)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}

struct ScrollBarView: View {
  @ObservedObject var status: ProgressModel
  let finish: () -> Void
  let cancel: () -> Void
  var backTitle: String? = nil
  @Environment(\.accessibilityReduceTransparency) var solid
  var body: some View {
    HStack(spacing: 8) {
      Button(action: cancel) {
        HStack(spacing: 4) {
          Image(systemName: "xmark")
            .font(.system(size: 10.5, weight: .semibold))
          Text(backTitle ?? tr("取消", "Cancel"))
            .font(.system(size: 12, weight: .medium))
            .lineLimit(1)
        }
        .padding(.horizontal, 10)
        .frame(height: 28)
        .background(Capsule().fill(Color.primary.opacity(0.10)))
      }
      .buttonStyle(.plain)

      Spacer(minLength: 4)

      if !status.ready {
        ProgressView().controlSize(.small)
      } else if status.problem {
        HStack(spacing: 4) {
          Image(systemName: "exclamationmark.triangle.fill")
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(Color.orange)
          Text(status.label.isEmpty ? tr("慢一点滚", "Scroll slower") : status.label)
            .font(.system(size: 11.5, weight: .medium))
            .foregroundStyle(Color.orange)
            .lineLimit(1)
        }
      } else if status.sectionCount <= 1 {
        HStack(spacing: 4) {
          Image(systemName: "arrow.down")
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(irisInk)
          Text(tr("滚动页面", "Scroll"))
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
      } else {
        HStack(spacing: 5) {
          Circle()
            .fill(iris)
            .frame(width: 6, height: 6)
          Text(tr("\(status.sectionCount) 段 · \(status.pixelHeight) px", "\(status.sectionCount) · \(status.pixelHeight) px"))
            .font(.system(size: 11, weight: .medium).monospacedDigit())
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
      }

      Spacer(minLength: 4)

      Button(action: finish) {
        HStack(spacing: 4) {
          Image(systemName: "checkmark")
            .font(.system(size: 10.5, weight: .bold))
          Text(tr("完成", "Done"))
            .font(.system(size: 12, weight: .semibold))
            .lineLimit(1)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 12)
        .frame(height: 28)
        .background(Capsule().fill(status.ready ? iris : Color.gray.opacity(0.45)))
      }
      .buttonStyle(.plain)
      .disabled(!status.ready)
      .help(tr("按回车或小键盘 Enter 完成长截图", "Press Return or Enter to finish"))
    }
    .padding(.horizontal, 8)
    .frame(width: backTitle == nil ? 244 : 268, height: 42)
    .shotGlass(21, solid: solid)
    .padding(8)
  }
}

// A click-through overlay shared by scrolling screenshots and movie capture.
// Its opening uses the same display-local top-left origin as the selection canvas.
final class CaptureShade: NSView {
  override var isFlipped: Bool { true }
  var opening: CGRect {
    didSet {
      guard oldValue != opening else { return }
      // Include both outlines when the target window moves or resizes.
      for rect in [oldValue, opening] {
        setNeedsDisplay(rect.insetBy(dx: -3, dy: -3).intersection(bounds))
      }
    }
  }

  static func panel(screen: CGRect, opening: CGRect) -> ShotPanel {
    let panel = ShotPanel(screen)
    panel.acceptsKeys = false
    panel.ignoresMouseEvents = true
    // A new panel on another display must stay behind the movable controls.
    panel.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue - 1)
    panel.contentView = CaptureShade(size: screen.size, opening: opening)
    return panel
  }

  init(size: CGSize, opening: CGRect) {
    self.opening = opening
    super.init(frame: CGRect(origin: .zero, size: size))
  }

  required init?(coder: NSCoder) { fatalError() }

  override func draw(_ dirtyRect: NSRect) {
    guard let context = NSGraphicsContext.current?.cgContext else { return }
    context.clear(dirtyRect)
    SelectionOverlay.dim(in: context, bounds: bounds, opening: opening)
    SelectionOverlay.outline(in: context, opening: opening)
  }
}

@MainActor final class ScrollSession {
  let source: ScrollSource
  let panel: ShotPanel
  let previewPanel: ShotPanel
  let shade: ShotPanel
  let status = ProgressModel()
  var task: Task<Void, Never>?
  private var liveStream: ScrollFrameStream?
  private var flushTask: Task<Void, Never>?
  let worker = ScrollWorker()
  private(set) var ended = false
  private(set) var exitRequested = false
  private var finishWhenReady = false
  var onWillEnd: (() -> Void)?
  var onEnd: ((CGImage?) -> Void)?
  init(source: ScrollSource, backTitle: String? = nil) {
    self.source = source
    let screen = source.screen.visibleFrame
    let box = source.frame.intersection(screen)
    let barWidth: CGFloat = backTitle == nil ? 260 : 284
    let barHeight: CGFloat = 58
    let y: CGFloat
    if box.isNull {
      y = screen.minY + 18
    } else if box.minY > screen.minY + barHeight + 8 {
      y = box.minY - barHeight - 4
    } else if box.maxY + barHeight + 8 <= screen.maxY {
      y = box.maxY + 4
    } else {
      // Full-height window or full screen: sit cleanly at bottom-center, never over browser tabs.
      y = screen.minY + 18
    }
    panel = ShotPanel(
      CGRect(
        x: max(screen.minX + 6, min(screen.maxX - barWidth - 6, source.frame.midX - barWidth / 2)),
        y: y, width: barWidth, height: barHeight))
    let previewFrame = ScrollPreviewLayout.panelFrame(
      opening: source.frame, visible: screen, imageSize: nil)
    previewPanel = ShotPanel(previewFrame)
    previewPanel.acceptsKeys = false
    previewPanel.ignoresMouseEvents = true
    previewPanel.level = .statusBar
    previewPanel.contentView = NSHostingView(rootView: ScrollPreviewView(status: status))
    shade = CaptureShade.panel(screen: source.screen.frame, opening: source.area)
    panel.isMovableByWindowBackground = true
    panel.contentView = NSHostingView(
      rootView: ScrollBarView(
        status: status, finish: { [weak self] in self?.handle(.enter) },
        cancel: { [weak self] in self?.end(false) }, backTitle: backTitle))
    panel.escape = { [weak self] in self?.handle(.escape) }
    panel.scrollKey = { [weak self] in self?.handle($0) }
  }

  func handle(_ key: ScrollKey) {
    guard !ended else { return }
    switch key {
    case .escape:
      // Esc leaves the entire capture. The back button restores a prior selection.
      exitRequested = true
      end(false)
    case .enter, .keypadEnter:
      if status.ready {
        end(true)
      } else if !status.problem {
        finishWhenReady = true
      }
    }
  }

  private func applyUpdate(_ update: ScrollWorker.Update, at now: TimeInterval) -> Bool {
    status.receive(update, at: now)
    if let thumb = update.thumbnail {
      let nextFrame = ScrollPreviewLayout.panelFrame(
        opening: source.frame, visible: source.screen.visibleFrame,
        imageSize: CGSize(width: thumb.width, height: thumb.height))
      if previewPanel.frame != nextFrame {
        previewPanel.setFrame(nextFrame, display: true, animate: false)
      }
    }
    if finishWhenReady && status.ready {
      end(true)
      return true
    }
    return false
  }

  private func scheduleThumbnailFlush() {
    flushTask?.cancel()
    flushTask = Task { [weak self] in
      try? await Task.sleep(for: .milliseconds(90))
      guard let self, !Task.isCancelled, !self.ended else { return }
      let now = ProcessInfo.processInfo.systemUptime
      if let update = try? await self.worker.flushThumbnail(at: now), !Task.isCancelled {
        _ = self.applyUpdate(update, at: now)
      }
    }
  }

  func start(firstFrame: CGImage? = nil) {
    task = Task { [weak self] in
      guard let self else { return }
      do {
        if let first = firstFrame {
          let update = try await self.worker.accept(first)
          guard !Task.isCancelled else { return }
          if self.applyUpdate(update, at: ProcessInfo.processInfo.systemUptime) { return }
        }
        if let spec = self.source.streamSpec {
          let stream = ScrollFrameStream(spec: spec)
          do {
            try await stream.start()
            guard !Task.isCancelled else {
              stream.stop()
              return
            }
            self.liveStream = stream
            defer {
              stream.stop()
              if self.liveStream === stream { self.liveStream = nil }
            }
            while !Task.isCancelled {
              guard let batch = await stream.nextBatch(), !batch.isEmpty else { break }
              if Task.isCancelled { return }
              let now = ProcessInfo.processInfo.systemUptime
              if let update = try await self.worker.acceptBatch(batch, at: now) {
                guard !Task.isCancelled else { return }
                if self.applyUpdate(update, at: now) { return }
                if update.delta > 0 && update.thumbnail == nil {
                  self.scheduleThumbnailFlush()
                }
              }
            }
            if Task.isCancelled || self.ended { return }
          } catch {
            // Fall back to one-shot polling if SCStream is unavailable.
          }
        }
        if firstFrame != nil {
          try await Task.sleep(for: .milliseconds(65))
        }
        while !Task.isCancelled {
          let started = ProcessInfo.processInfo.systemUptime
          let image = try await self.source.take()
          if Task.isCancelled { return }
          let update = try await self.worker.accept(image)
          guard !Task.isCancelled else { return }
          let now = ProcessInfo.processInfo.systemUptime
          if self.applyUpdate(update, at: now) { return }
          let interval = update.delta == 0 && update.thumbnail == nil ? 0.08 : 0.045
          let remaining = interval - (now - started)
          if remaining > 0 { try await Task.sleep(for: .seconds(remaining)) }
        }
      } catch {
        if Task.isCancelled { return }
        self.status.problem = true
        self.status.label =
          self.status.ready
          ? tr("采集停止，可保留已拼接的部分", "Capture stopped. You can keep the stitched portion.")
          : tr("采集失败，请取消重试", "Capture failed. Cancel and try again.")
      }
    }
  }
  func end(_ keep: Bool) {
    guard !ended else { return }
    ended = true
    onWillEnd?()
    onWillEnd = nil
    flushTask?.cancel()
    flushTask = nil
    liveStream?.stop()
    liveStream = nil
    task?.cancel()
    panel.orderOut(nil)
    previewPanel.orderOut(nil)
    shade.orderOut(nil)
    if !keep {
      onEnd?(nil)
      return
    }
    Task { [self] in
      do {
        let output = try await worker.finish()
        onEnd?(output)
      } catch {
        onEnd?(nil)
        NSAlert(error: error).runModal()
      }
    }
  }
}
