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
    static func fullScreen(size: CGSize) -> Self {
      .init(id: kCGNullWindowID, rect: CGRect(origin: .zero, size: size), name: tr("全屏", "Full Screen"))
    }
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
  func clearHover() {
    guard position != nil || active != nil else { return }
    position = nil
    active = nil
  }
  func track(_ point: CGPoint) {
    if position == point { return }
    position = point
    hover?(windows.first { $0.rect.contains(point) }?.id)
  }
  override func mouseMoved(with e: NSEvent) {
    let p = convert(e.locationInWindow, from: nil)
    guard p.x >= bounds.minX && p.x <= bounds.maxX && p.y >= bounds.minY && p.y <= bounds.maxY
    else {
      clearHover()
      return
    }
    if window?.isKeyWindow == false {
      window?.makeKey()
      window?.makeFirstResponder(self)
    }
    track(p)
  }
  override func mouseEntered(with e: NSEvent) { mouseMoved(with: e) }
  override func mouseExited(with e: NSEvent) {
    clearHover()
  }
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
    SelectionOverlay.dim(in: c, bounds: bounds, opening: target?.rect ?? .zero)
    guard let target else { return }
    let r = target.rect
    // A fully transparent pixel of a borderless panel passes the click
    // through to the underlying app. This tint is never part of the capture.
    c.setFillColor(brandNS.withAlphaComponent(target.id == kCGNullWindowID ? 0.01 : 0.035).cgColor)
    c.fill(r)
    c.setStrokeColor(brandNS.cgColor)
    c.setLineWidth(3)
    c.stroke(r.insetBy(dx: 1.5, dy: 1.5))
    let text = tr("\(target.name)   ·   单击\(recording ? "预览录屏" : "截取")   Tab 切换   Esc 取消", "\(target.name)   ·   Click to \(recording ? "preview recording" : "capture")   Tab to switch   Esc to cancel") as NSString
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

// Keep the Window Server's front-to-back order and point bounds together.
// ScreenCaptureKit may align an odd global origin outward on another display.
// Use the very same bounds for the highlight and the output pixel dimensions.
struct CaptureWindow {
  let source: SCWindow
  let frame: CGRect
  var windowID: CGWindowID { source.windowID }

  static func ordered(_ windows: [SCWindow]) -> [CaptureWindow] {
    let list =
      CGWindowListCopyWindowInfo(
        [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
    guard let list else { return windows.map { CaptureWindow(source: $0, frame: $0.frame) } }
    let byID = Dictionary(
      windows.map { ($0.windowID, $0) }, uniquingKeysWith: { first, _ in first })
    return list.compactMap { info in
      guard let id = info[kCGWindowNumber as String] as? CGWindowID, let window = byID[id],
        let owner = info[kCGWindowOwnerPID as String] as? pid_t,
        window.owningApplication?.processID == owner
      else { return nil }
      let bounds = info[kCGWindowBounds as String] as? [String: Any]
      let frame =
        bounds.flatMap { CGRect(dictionaryRepresentation: $0 as CFDictionary) } ?? window.frame
      guard !frame.isEmpty, !frame.isInfinite else { return nil }
      return CaptureWindow(source: window, frame: frame)
    }
  }
}

extension SafeShotApp {
  func orderedWindows(in content: SCShareableContent) -> [CaptureWindow] {
    CaptureWindow.ordered(
      content.windows.filter {
        $0.windowLayer == 0 && $0.frame.width > 60 && $0.frame.height > 40
          && $0.owningApplication != nil
          && $0.owningApplication?.processID != ProcessInfo.processInfo.processIdentifier
      })
  }

  func candidates(_ windows: [CaptureWindow], on screen: NSScreen) -> [WindowPicker.Candidate] {
    guard let main = NSScreen.screens.first else { return [] }
    let space = ScreenSpace(frame: screen.frame, primaryHeight: main.frame.height)
    return windows.compactMap {
      let rect = space.local($0.frame)
      guard CGRect(origin: .zero, size: screen.frame.size).intersects(rect) else { return nil }
      return .init(
        id: $0.windowID, rect: rect, name: $0.source.owningApplication?.applicationName ?? "")
    }
  }

  func enableWindowPicking(
    on canvas: CanvasView, panel: ShotPanel, screen: NSScreen,
    windows: [CaptureWindow], display: DisplayShot? = nil, recording: Bool = false
  ) {
    canvas.windowTargets =
      candidates(windows, on: screen) + [.fullScreen(size: screen.frame.size)]
    canvas.broadcastHover = { [weak self, weak canvas] _ in
      for p in self?.panels ?? [] {
        if let other = p.contentView as? CanvasView, other !== canvas {
          other.clearPointer()
        }
      }
    }
    canvas.pickWindow = { [weak self, weak panel, weak canvas] id in
      guard let self, let panel, self.panels.contains(panel), let canvas else { return }
      if id == kCGNullWindowID {
        if recording {
          self.closeCapture(restoreFocus: false)
          self.movies.select(
            screen: screen, area: CGRect(origin: .zero, size: screen.frame.size),
            window: nil, action: .recordScreen)
        } else if canvas.wantLong, let display {
          let source = ScrollSource(display: display, area: canvas.bounds)
          self.startScroll(source, firstFrame: canvas.source, canReturn: false)
        } else {
          canvas.commitScreen?()
          if canvas.completeOnRelease {
            canvas.showTarget(nil)
            canvas.crop = canvas.bounds
            canvas.output?(.capture)
          } else {
            canvas.selectFullScreen()
          }
        }
        return
      }
      guard let target = windows.first(where: { $0.windowID == id }) else { return }
      self.selectWindow(
        target, screen: screen, recording: recording, display: display,
        background: canvas.source, startScrolling: canvas.wantLong)
    }
  }

  func selectWindow(
    _ target: CaptureWindow, screen: NSScreen, recording: Bool = false,
    display: DisplayShot? = nil, background: CGImage? = nil, startScrolling: Bool = false
  ) {
    closeCapture(restoreFocus: false)
    if recording {
      movies.select(screen: screen, area: nil, window: target.source, action: .recordWindow)
      return
    }
    busy = true
    Task { [self] in
      defer { busy = false }
      do {
        try await takeWindow(
          target, on: screen, display: display, background: background,
          startScrolling: startScrolling)
      } catch {
        closeCapture()
        report(error)
      }
    }
  }

  func chooseWindow(_ content: SCShareableContent, recording: Bool = false) throws {
    let windows = orderedWindows(in: content)
    for screen in NSScreen.screens {
      let panel = ShotPanel(captureScreen: screen)
      let view = WindowPicker(frame: CGRect(origin: .zero, size: screen.frame.size))
      view.recording = recording
      view.windows = candidates(windows, on: screen) + [.fullScreen(size: screen.frame.size)]
      view.hover = { [weak self, weak view] id in
        for p in self?.panels ?? [] {
          let picker = p.contentView as? WindowPicker
          if picker === view {
            picker?.active = id
          } else {
            picker?.clearHover()
          }
        }
      }
      view.select = { [weak self, weak panel] id in
        guard let self, let panel, self.panels.contains(panel) else { return }
        guard let id else {
          self.closeCapture()
          return
        }
        if id == kCGNullWindowID {
          self.closeCapture(restoreFocus: false)
          if recording {
            self.movies.select(
              screen: screen, area: CGRect(origin: .zero, size: screen.frame.size),
              window: nil, action: .recordScreen)
          } else {
            self.busy = true
            Task { [self] in
              defer { self.busy = false }
              do {
                let shot = try DisplayShot(screen, content: content)
                let image = try await shot.take()
                let area = CGRect(origin: .zero, size: screen.frame.size)
                let source = ScrollSource(display: shot, area: area)
                if CaptureDelivery().floating {
                  self.showSelection(image, display: shot)
                } else {
                  self.completeCapture(image, on: screen, source: source)
                }
              } catch {
                self.closeCapture()
                self.report(error)
              }
            }
          }
          return
        }
        guard let target = windows.first(where: { $0.windowID == id }) else {
          self.closeCapture()
          return
        }
        let display = recording ? nil : try? DisplayShot(screen, content: content)
        self.selectWindow(target, screen: screen, recording: recording, display: display)
      }
      panel.contentView = view
      panel.escape = { [weak self] in self?.closeCapture() }
      panels.append(panel)
    }
    presentCapturePanels(at: NSEvent.mouseLocation)
  }
}
