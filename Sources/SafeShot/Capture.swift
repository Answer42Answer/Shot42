import AppKit
import CoreVideo
import Pixels
import ScreenCaptureKit
import SwiftUI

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

// Keep the original capture coordinates separate from the draggable editing panel.
@MainActor struct ScrollSource {
  let screen: NSScreen
  let area: CGRect
  private let display: CaptureDisplay
  let take: () async throws -> CGImage

  init(screen: NSScreen, area: CGRect, take: @escaping () async throws -> CGImage) {
    self.screen = screen
    self.area = area
    self.display = CaptureDisplay(screen)
    self.take = take
  }

  init(display: DisplayShot, area: CGRect) {
    self.init(screen: display.screen, area: area) { try await display.take(region: area) }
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
  func add(_ next: CGImage) throws -> Int {
    guard next.width == width, next.height == last.h else { throw ShotError.lost }
    let current = try Raster(next)
    var seam: Int32 = 0
    let shift = Int(ss_scroll_match(last.bytes, current.bytes, Int32(width), Int32(last.h), &seam))
    if shift > 0 {
      guard height + shift <= Raster.limit / width, height + shift <= 32000 else {
        throw ShotError.large
      }
      // The verified seam is inside the moving overlap, away from pinned bars.
      let cut = Int(seam)
      let from = previousCut ?? 0
      guard cut > from, cut >= shift, cut <= last.h else { return -1 }
      parts.append(Data(bytes: last.bytes + from * width * 4, count: (cut - from) * width * 4))
      previousCut = cut - shift
      last = current
      height += shift
    }
    return shift
  }
  private var previousCut: Int?
  // Nearest-neighbour overview using the retained strips. Never build the
  // full-length image just to update a thumbnail.
  func thumbnail() throws -> CGImage {
    let ratio = min(340 / CGFloat(width), 960 / CGFloat(height), 1)
    let out = try Raster(max(1, Int(CGFloat(width) * ratio)), max(1, Int(CGFloat(height) * ratio)))
    var index = 0
    var top = 0
    for y in 0..<out.h {
      let row = y * height / out.h
      while index < parts.count {
        let rows = parts[index].count / (4 * width)
        if top + rows > row { break }
        top += rows
        index += 1
      }
      func drawRow(_ start: UnsafePointer<UInt8>) {
        for x in 0..<out.w {
          memcpy(out.bytes + 4 * (y * out.w + x), start + 4 * (x * width / out.w), 4)
        }
      }
      if index == parts.count {
        drawRow(UnsafePointer(last.bytes + (row - top + (previousCut ?? 0)) * width * 4))
      } else {
        parts[index].withUnsafeBytes { (data: UnsafeRawBufferPointer) in
          drawRow(data.baseAddress!.assumingMemoryBound(to: UInt8.self) + (row - top) * width * 4)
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
  }
  private var stitch: Stitcher?
  func accept(_ image: CGImage) throws -> Update {
    let delta: Int
    let first = stitch == nil
    if let stitch {
      delta = try stitch.add(image)
    } else {
      stitch = try Stitcher(image)
      delta = 0
    }
    guard let stitch else { throw ShotError.render }
    return Update(
      delta: delta, count: stitch.count, height: stitch.height,
      thumbnail: delta > 0 || first ? try stitch.thumbnail() : nil)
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
    if let thumbnail = update.thumbnail {
      self.thumbnail = thumbnail
      sectionCount = update.count
      pixelHeight = update.height
      summary = tr("\(update.count) 段   ·   \(update.height) px", "\(update.count) sections   ·   \(update.height) px")
      ready = true
    }
    if update.delta < 0 {
      // Ignore a transient scroll animation or overlay. Keep the last accepted frame.
      let since = missedSince ?? now
      missedSince = since
      if now - since >= 0.45 && !problem {
        problem = true
        label = tr("向上滚回上一段，再慢慢向下滚动", "Scroll back to the last section, then down slowly")
      }
    } else if missedSince != nil || update.thumbnail != nil {
      missedSince = nil
      problem = false
      label = tr("在选区内向下滚动", "Scroll down inside the selection")
    }
  }
}
struct ScrollPreviewLayout {
  static let maxImageWidth: CGFloat = 158
  static let matteBorder: CGFloat = 5
  static let shadowPad: CGFloat = 12
  static let gap: CGFloat = 14

  static func panelFrame(opening: CGRect, visible: CGRect, imageSize: CGSize?) -> CGRect {
    let inset = matteBorder + shadowPad
    let maxImgH = max(120, min(visible.height - 48 - inset * 2, max(260, opening.height + 36)))
    let sourceSize = imageSize ?? opening.size
    let aspect = max(0.22, sourceSize.height / max(1, sourceSize.width))
    let imgW = min(maxImageWidth, max(64, maxImgH / aspect))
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

    let preferredY = opening.minY + 8
    let minY = visible.minY + 8
    let maxY = max(minY, visible.maxY - panelH - 8)
    let y = max(minY, min(maxY, preferredY))
    return CGRect(x: floor(x), y: floor(y), width: panelW, height: panelH)
  }
}

struct ScrollPreviewView: View {
  @ObservedObject var status: ProgressModel

  var body: some View {
    Group {
      if let image = status.thumbnail {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        let innerShape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        ZStack(alignment: .bottomTrailing) {
          Image(decorative: image, scale: 2)
            .resizable()
            .scaledToFit()
            .clipShape(innerShape)
            .overlay(innerShape.strokeBorder(Color.black.opacity(0.08), lineWidth: 0.75))

          if status.pixelHeight > 0 {
            Text("\(status.pixelHeight) px")
              .font(.system(size: 10, weight: .semibold, design: .rounded))
              .monospacedDigit()
              .foregroundStyle(.white)
              .padding(.horizontal, 6)
              .padding(.vertical, 2.5)
              .background(Capsule().fill(Color.black.opacity(0.68)))
              .padding(6)
          }
        }
        .padding(ScrollPreviewLayout.matteBorder)
        .background(Color.white, in: shape)
        .overlay(shape.strokeBorder(Color.black.opacity(0.10), lineWidth: 0.75))
        .shadow(color: .black.opacity(0.28), radius: 10, y: 4)
        .padding(ScrollPreviewLayout.shadowPad)
      }
    }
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
    let showNotice = status.problem || status.panelKeysOnly
    VStack(spacing: 6) {
      HStack(spacing: 10) {
        Button(action: cancel) {
          HStack(spacing: 5) {
            Image(systemName: "xmark")
              .font(.system(size: 11, weight: .semibold))
            Text(backTitle ?? tr("取消", "Cancel"))
              .font(.system(size: 12.5, weight: .medium))
          }
          .padding(.horizontal, 12)
          .frame(height: 30)
          .background(Capsule().fill(Color.primary.opacity(0.10)))
        }
        .buttonStyle(.plain)

        Spacer(minLength: 4)

        if !status.ready {
          HStack(spacing: 6) {
            ProgressView().controlSize(.small)
            Text(tr("准备中…", "Preparing…"))
              .font(.system(size: 12, weight: .medium))
              .foregroundStyle(.secondary)
          }
        } else if status.sectionCount <= 1 {
          HStack(spacing: 5) {
            Image(systemName: "arrow.down")
              .font(.system(size: 11, weight: .semibold))
              .foregroundStyle(irisInk)
            Text(tr("向下滚动", "Scroll down"))
              .font(.system(size: 12, weight: .medium))
              .foregroundStyle(.secondary)
          }
        } else {
          Text(tr("\(status.sectionCount) 段 · \(status.pixelHeight) px", "\(status.sectionCount) × \(status.pixelHeight) px"))
            .font(.system(size: 12, weight: .semibold, design: .rounded))
            .monospacedDigit()
            .foregroundStyle(.secondary)
        }

        Spacer(minLength: 4)

        Button(action: finish) {
          HStack(spacing: 5) {
            Image(systemName: "checkmark")
              .font(.system(size: 11, weight: .bold))
            Text(status.problem ? tr("保留已拼接", "Keep partial") : tr("完成", "Done"))
              .font(.system(size: 12.5, weight: .semibold))
          }
          .foregroundStyle(.white)
          .padding(.horizontal, 14)
          .frame(height: 30)
          .background(Capsule().fill(status.ready ? iris : Color.gray.opacity(0.45)))
        }
        .buttonStyle(.plain)
        .disabled(!status.ready)
        .help(tr("按回车或小键盘 Enter 完成长截图", "Press Return or Enter to finish"))
      }

      if showNotice {
        Text(
          status.panelKeysOnly && !status.problem
            ? tr("快捷键冲突，点工具条后再按键", "Shortcut conflict. Click the toolbar first.")
            : status.label
        )
        .font(.system(size: 11.5, weight: .medium))
        .foregroundStyle(status.problem ? Color.orange : .secondary)
        .lineLimit(1)
      }
    }
    .padding(.horizontal, 12)
    .padding(.vertical, 9)
    .frame(width: 344, height: showNotice ? 74 : 50)
    .shotGlass(25, solid: solid)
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
    let barWidth: CGFloat = 360
    let barHeight: CGFloat = 92
    let y =
      box.isNull
      ? screen.midY - barHeight / 2
      : box.minY > screen.minY + 96
        ? box.minY - 82
        : min(screen.maxY - barHeight, box.maxY + 6)
    panel = ShotPanel(
      CGRect(
        x: max(screen.minX, min(screen.maxX - barWidth, source.frame.midX - barWidth / 2)),
        y: y, width: barWidth, height: barHeight))
    let previewFrame = ScrollPreviewLayout.panelFrame(
      opening: source.frame, visible: screen, imageSize: nil)
    previewPanel = ShotPanel(previewFrame)
    previewPanel.acceptsKeys = false
    previewPanel.ignoresMouseEvents = true
    previewPanel.level = .floating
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

  func start(firstFrame: CGImage? = nil) {
    task = Task { [weak self] in
      var seed = firstFrame
      while !Task.isCancelled {
        guard let self else { return }
        do {
          let started = ProcessInfo.processInfo.systemUptime
          // Seed the stitcher with the exact image the user chose, even if
          // the page has already scrolled before the first live sample.
          let image: CGImage
          if let first = seed {
            image = first
            seed = nil
          } else {
            image = try await self.source.take()
          }
          if Task.isCancelled { return }
          let update = try await self.worker.accept(image)
          guard !Task.isCancelled else { return }
          let now = ProcessInfo.processInfo.systemUptime
          self.status.receive(update, at: now)
          if let thumb = update.thumbnail {
            let nextFrame = ScrollPreviewLayout.panelFrame(
              opening: self.source.frame, visible: self.source.screen.visibleFrame,
              imageSize: CGSize(width: thumb.width, height: thumb.height))
            if self.previewPanel.frame != nextFrame {
              self.previewPanel.setFrame(nextFrame, display: true, animate: false)
            }
          }
          if self.finishWhenReady && self.status.ready {
            self.end(true)
            return
          }
          // Budget capture and matching together instead of adding a full sleep
          // after each frame. Keep enough overlap during trackpad momentum.
          let interval = update.delta == 0 && update.thumbnail == nil ? 0.10 : 0.065
          let remaining = interval - (now - started)
          if remaining > 0 { try await Task.sleep(for: .seconds(remaining)) }
        } catch {
          if Task.isCancelled { return }
          self.status.problem = true
          self.status.label = self.status.ready ? tr("采集停止，可保留已拼接的部分", "Capture stopped. You can keep the stitched portion.") : tr("采集失败，请取消重试", "Capture failed. Cancel and try again.")
          return
        }
      }
    }
  }
  func end(_ keep: Bool) {
    guard !ended else { return }
    ended = true
    onWillEnd?()
    onWillEnd = nil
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
