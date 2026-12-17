import AppKit
import CoreVideo
import Pixels
import ScreenCaptureKit
import SwiftUI

@MainActor struct DisplayShot {
  let screen: NSScreen
  let filter: SCContentFilter
  let scale: CGFloat
  init(_ screen: NSScreen, content: SCShareableContent) throws {
    let id = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?
      .uint32Value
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
    let rect = region ?? CGRect(origin: .zero, size: screen.frame.size)
    if let region = region { config.sourceRect = region }
    config.width = Int((rect.width * scale).rounded())
    config.height = Int((rect.height * scale).rounded())
    config.showsCursor = region == nil && UserDefaults.standard.bool(forKey: "pointer")
    config.pixelFormat = kCVPixelFormatType_32BGRA
    return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
  }
}

final class ShotPanel: NSPanel {
  override var canBecomeKey: Bool { true }
  override var canBecomeMain: Bool { true }
  var escape: (() -> Void)?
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
    let shift = Int(ss_shift(last.bytes, current.bytes, Int32(width), Int32(last.h)))
    if shift > 0 {
      guard height + shift <= Raster.limit / width, height + shift <= 32000 else {
        throw ShotError.large
      }
      // Split at the middle of the matched overlap so fixed headers/footers only occur once.
      let end = (last.h + shift) / 2
      let cut = min(end, last.h - last.h / 10)
      // For large jumps the next frame starts earlier than its midpoint.
      let from = previousCut ?? 0
      parts.append(Data(bytes: last.bytes + from * width * 4, count: (cut - from) * width * 4))
      previousCut = cut - shift
      last = current
      height += shift
    }
    return shift
  }
  private var previousCut: Int?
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

final class ProgressModel: ObservableObject {
  @Published var label = "准备中…"
  @Published var problem = false
  @Published var ready = false
}
struct ScrollBarView: View {
  @ObservedObject var status: ProgressModel
  let finish: () -> Void
  let cancel: () -> Void
  @Environment(\.accessibilityReduceTransparency) var solid
  var body: some View {
    HStack(spacing: 12) {
      Image(systemName: "arrow.up.and.down").foregroundStyle(status.problem ? Color.orange : iris)
      Text(status.label).monospacedDigit().font(.callout).lineLimit(2)
      Spacer()
      Button("取消", action: cancel)
      Button("完成", action: finish).buttonStyle(.borderedProminent).tint(iris).disabled(
        !status.ready)
    }.padding(14).shotGlass(22, solid: solid).padding(8)
  }
}

@MainActor final class ScrollSession {
  let display: DisplayShot
  let area: CGRect
  let panel: ShotPanel
  let border: ShotPanel
  let status = ProgressModel()
  var task: Task<Void, Never>?
  var stitch: Stitcher?
  var onEnd: ((CGImage?) -> Void)?
  init(display: DisplayShot, area: CGRect) {
    self.display = display
    self.area = area
    let screen = display.screen.frame
    let box = CGRect(
      x: screen.minX + area.minX, y: screen.maxY - area.maxY, width: area.width, height: area.height
    )
    let y = box.minY > screen.minY + 100 ? box.minY - 80 : min(screen.maxY - 110, box.maxY + 4)
    panel = ShotPanel(
      CGRect(
        x: max(screen.minX, min(screen.maxX - 440, box.midX - 220)), y: y, width: 440, height: 78))
    border = ShotPanel(box.insetBy(dx: -2, dy: -2))
    border.ignoresMouseEvents = true
    let outline = NSView(frame: CGRect(origin: .zero, size: border.frame.size))
    outline.wantsLayer = true
    outline.layer?.borderColor = NSColor.systemPurple.cgColor
    outline.layer?.borderWidth = 2
    border.contentView = outline
    panel.isMovableByWindowBackground = true
    panel.contentView = NSHostingView(
      rootView: ScrollBarView(
        status: status, finish: { [weak self] in self?.end(true) },
        cancel: { [weak self] in self?.end(false) }))
    panel.escape = { [weak self] in self?.end(false) }
  }
  func start() {
    border.orderFrontRegardless()
    panel.makeKeyAndOrderFront(nil)
    task = Task { [weak self] in
      while !Task.isCancelled {
        guard let self = self else { return }
        do {
          let image = try await self.display.take(region: self.area)
          if Task.isCancelled { return }
          if let s = self.stitch {
            let delta = try s.add(image)
            self.status.problem = delta < 0
            self.status.label = delta < 0 ? "未匹配，往回滚动一点再试" : "\(s.count) 段 · \(s.height) px  慢慢向下滚动"
          } else {
            self.stitch = try Stitcher(image)
            self.status.ready = true
            self.status.label = "缓慢向下滚动，每次约三分之一屏"
          }
          try await Task.sleep(nanoseconds: 450_000_000)
        } catch {
          if Task.isCancelled { return }
          self.status.problem = true
          self.status.label = self.stitch == nil ? "采集失败，请取消重试" : "采集停止，可保留已拼接的部分"
          return
        }
      }
    }
  }
  func end(_ keep: Bool) {
    task?.cancel()
    panel.orderOut(nil)
    border.orderOut(nil)
    do { onEnd?(keep ? try stitch?.finish() : nil) } catch {
      onEnd?(nil)
      NSAlert(error: error).runModal()
    }
  }
}
