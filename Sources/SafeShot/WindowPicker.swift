import AppKit
import ScreenCaptureKit

// ScreenCaptureKit and CGWindowList use a top-left global origin. AppKit
// screen frames use the lower-left corner of the primary screen.
struct ScreenSpace {
  let frame: CGRect
  let primaryHeight: CGFloat
  var topLeft: CGPoint { CGPoint(x: frame.minX, y: primaryHeight - frame.maxY) }
  func local(_ r: CGRect) -> CGRect { r.offsetBy(dx: -topLeft.x, dy: -topLeft.y) }
  func global(_ local: CGRect) -> CGRect {
    CGRect(
      x: frame.minX + local.minX, y: frame.maxY - local.maxY, width: local.width,
      height: local.height)
  }
}

final class WindowPicker: NSView {
  struct Candidate {
    let id: CGWindowID
    let rect: CGRect
    let name: String
  }
  override var acceptsFirstResponder: Bool { true }
  override var isFlipped: Bool { true }
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  var windows: [Candidate] = []
  var recording = false
  var select: ((CGWindowID?) -> Void)?
  var hover: ((CGWindowID?) -> Void)?
  var active: CGWindowID? { didSet { if oldValue != active { needsDisplay = true } } }
  private var position: CGPoint?
  private var underPointer: [Candidate] {
    guard let position else { return [] }
    return windows.filter { $0.rect.contains(position) }
  }
  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    for t in trackingAreas { removeTrackingArea(t) }
    addTrackingArea(
      NSTrackingArea(
        rect: .zero, options: [.inVisibleRect, .activeAlways, .mouseMoved, .mouseEnteredAndExited],
        owner: self))
  }
  func track(_ point: CGPoint) {
    if position == point { return }
    position = point
    hover?(underPointer.first?.id)
  }
  override func mouseMoved(with e: NSEvent) {
    if window?.isKeyWindow == false {
      window?.makeKey()
      window?.makeFirstResponder(self)
    }
    track(convert(e.locationInWindow, from: nil))
  }
  override func mouseEntered(with e: NSEvent) { mouseMoved(with: e) }
  override func mouseDown(with e: NSEvent) {
    track(convert(e.locationInWindow, from: nil))
    if let active { select?(active) }
  }
  override func rightMouseDown(with e: NSEvent) { select?(nil) }
  override func keyDown(with e: NSEvent) {
    switch e.keyCode {
    case 53: select?(nil)
    case 36, 76: if let active { select?(active) }
    case 48:
      let items = underPointer
      if !items.isEmpty {
        let i = items.firstIndex(where: { $0.id == active }) ?? 0
        hover?(items[(i + 1) % items.count].id)
      }
    default: super.keyDown(with: e)
    }
  }
  override func draw(_ dirtyRect: NSRect) {
    guard let c = NSGraphicsContext.current?.cgContext else { return }
    let target = windows.first { $0.id == active }
    c.addRect(bounds)
    if let r = target?.rect { c.addRect(r) }
    c.setFillColor(NSColor.black.withAlphaComponent(0.42).cgColor)
    c.fillPath(using: .evenOdd)
    guard let target else { return }
    let r = target.rect
    // A fully transparent pixel of a borderless panel passes the click
    // through to the underlying app. This tint is never part of the capture.
    c.setFillColor(brandNS.withAlphaComponent(0.035).cgColor)
    c.fill(r)
    c.setStrokeColor(brandNS.cgColor)
    c.setLineWidth(3)
    c.stroke(r.insetBy(dx: 1.5, dy: 1.5))
    let text = "\(target.name)   ·   单击\(recording ? "预览录屏" : "截取")   Tab 切换   Esc 取消" as NSString
    let attrs: [NSAttributedString.Key: Any] = [
      .font: NSFont.systemFont(ofSize: 13, weight: .medium), .foregroundColor: NSColor.white,
    ]
    let size = text.size(withAttributes: attrs)
    let box = r.intersection(bounds)
    if box.width > 80, box.height > 40 {
      let badge = CGRect(
        x: min(bounds.width - size.width - 36, max(4, box.midX - size.width / 2 - 16)),
        y: max(8, box.midY - 18), width: size.width + 32, height: 36)
      NSColor.black.withAlphaComponent(0.84).setFill()
      NSBezierPath(roundedRect: badge, xRadius: 18, yRadius: 18).fill()
      text.draw(
        at: CGPoint(x: badge.minX + 16, y: badge.midY - size.height / 2), withAttributes: attrs)
    }
  }
}

extension SafeShotApp {
  func chooseWindow(_ content: SCShareableContent, recording: Bool = false) throws {
    guard let main = NSScreen.screens.first else { throw ShotError.lost }
    let ordered =
      CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
      as? [[String: Any]] ?? []
    var rank: [CGWindowID: Int] = [:]
    for (i, info) in ordered.enumerated() {
      if let id = info[kCGWindowNumber as String] as? CGWindowID { rank[id] = i }
    }
    let windows = content.windows.filter {
      $0.windowLayer == 0 && $0.frame.width > 60 && $0.frame.height > 40
        && $0.owningApplication != nil
        && $0.owningApplication?.processID != ProcessInfo.processInfo.processIdentifier
    }.sorted { rank[$0.windowID, default: Int.max] < rank[$1.windowID, default: Int.max] }
    guard !windows.isEmpty else { throw ShotError.lost }
    let current = currentScreen
    NSApp.activate(ignoringOtherApps: true)
    for screen in NSScreen.screens {
      let coordinates = ScreenSpace(frame: screen.frame, primaryHeight: main.frame.height)
      let panel = ShotPanel(screen.frame)
      let view = WindowPicker(frame: CGRect(origin: .zero, size: screen.frame.size))
      view.recording = recording
      view.windows = windows.map {
        .init(
          id: $0.windowID, rect: coordinates.local($0.frame),
          name: $0.owningApplication?.applicationName ?? "")
      }
      view.hover = { [weak self] id in
        for p in self?.panels ?? [] { (p.contentView as? WindowPicker)?.active = id }
      }
      view.select = { [weak self] id in
        guard let self else { return }
        self.closeCapture()
        guard let id, let target = windows.first(where: { $0.windowID == id }) else { return }
        if recording {
          self.movies.select(screen: screen, area: nil, window: target, action: .recordWindow)
          return
        }
        let selectedScreen = screen
        self.busy = true
        Task { [self] in
          defer { self.busy = false }
          do { try await self.takeWindow(target, on: selectedScreen) } catch { self.report(error) }
        }
      }
      panel.contentView = view
      panel.escape = { [weak self] in self?.closeCapture() }
      panels.append(panel)
      panel.reveal()
      if screen == current {
        panel.makeKey()
        panel.makeFirstResponder(view)
      }
    }
    if let key = panels.first(where: { $0.isKeyWindow }) {
      (key.contentView as? WindowPicker)?.track(
        key.mouseLocationOutsideOfEventStream.applying(
          CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: key.frame.height)))
    }
  }
}
