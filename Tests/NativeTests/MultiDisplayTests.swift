import AppKit
import ScreenCaptureKit
import XCTest

@testable import SafeShot

// No desktop pixels, system events or recording sessions. Presentations are
// intercepted so even the panels on physically attached displays stay hidden.
@MainActor final class MultiDisplayTests: XCTestCase {
  private let lower = CGRect(x: 0, y: 0, width: 1728, height: 1117)
  private let upper = CGRect(x: -397, y: 1117, width: 2560, height: 1440)

  func testPointerOnTopEdgeAndVerticalSeam() async {
    for (point, expected) in [
      (CGPoint(x: 42, y: upper.maxY), upper),
      (CGPoint(x: -396, y: upper.minY + 0.5), upper),
      (CGPoint(x: 42, y: lower.maxY), lower),
      (CGPoint(x: 42, y: lower.maxY + 0.5), upper),
    ] {
      XCTAssertEqual([lower, upper].filter { CaptureDisplay.contains(point, in: $0) }, [expected])
    }
  }

  private func drag(_ canvas: CanvasView, from a: CGPoint, to b: CGPoint) throws {
    let panel = try XCTUnwrap(canvas.window)
    XCTAssertFalse(panel.isVisible)
    func event(_ kind: NSEvent.EventType, _ p: CGPoint) throws -> NSEvent {
      try XCTUnwrap(NSEvent.mouseEvent(
        with: kind, location: canvas.convert(p, to: nil), modifierFlags: [],
        timestamp: 0, windowNumber: panel.windowNumber, context: nil, eventNumber: 1,
        clickCount: 1, pressure: 1))
    }
    canvas.mouseDown(with: try event(.leftMouseDown, a))
    canvas.mouseDragged(with: try event(.leftMouseDragged, b))
    canvas.mouseUp(with: try event(.leftMouseUp, b))
  }

  private func canvas(_ app: SafeShotApp, panel: ShotPanel, scale: CGFloat) throws -> CanvasView {
    let image = try Raster(800, 520).image()
    let canvas = CanvasView(image, scale: scale)
    panel.contentView = canvas
    app.panels.append(panel)
    app.bindSelection(canvas, to: panel)
    return canvas
  }

  func testMisclickAndAbandonedWindowDragAllowOtherScreen() async throws {
    _ = NSApplication.shared
    let app = SafeShotApp()
    defer { app.closeCapture() }
    var focused: ShotPanel?
    app.presentShot = { panel, mode in
      XCTAssertFalse(panel.isVisible)
      if mode == .editor { focused = panel }
    }
    let main = ShotPanel(CGRect(origin: lower.origin, size: CGSize(width: 800, height: 520)))
    let other = ShotPanel(CGRect(origin: upper.origin, size: CGSize(width: 400, height: 260)))
    let first = try canvas(app, panel: main, scale: 1)
    let second = try canvas(app, panel: other, scale: 2)
    let anchor = CGPoint(x: 45, y: 75)
    app.presentCapturePanels(at: CGPoint(x: 60, y: 100))
    XCTAssertTrue(focused === main)
    try drag(first, from: anchor, to: anchor)
    XCTAssertEqual(app.panels.count, 2)
    first.windowTargets = [.init(id: 42, rect: first.bounds, name: "Fixture")]
    first.pickWindow = { _ in XCTFail("A drag must not pick the window") }
    try drag(first, from: anchor, to: CGPoint(x: 170, y: 77))
    XCTAssertTrue(first.crop.isEmpty)
    XCTAssertEqual(app.panels.count, 2)
    app.presentCapturePanels(at: CGPoint(x: -370, y: 1200))
    XCTAssertTrue(focused === other)
    XCTAssertTrue(other.firstResponder === second)
    try drag(second, from: anchor, to: CGPoint(x: 245, y: 175))
    XCTAssertEqual(app.panels.count, 1)
    XCTAssertTrue(app.panels.first === other)
    XCTAssertEqual(try second.selectionImage().width, 400)
    XCTAssertEqual(try second.selectionImage().height, 200)
    focused = nil
    app.begin(.area, fromShortcut: true)
    XCTAssertTrue(focused === other)
    XCTAssertFalse(app.busy)
    XCTAssertEqual(second.crop, CGRect(x: 45, y: 75, width: 200, height: 100))
  }

  func testRepeatedShortcutRestoresEveryConnectedDisplay() async throws {
    _ = NSApplication.shared
    for action in [Action.area, .scroll, .recordArea] {
      let app = SafeShotApp()
      defer { app.closeCapture() }
      var order: [ShotPanel] = []
      app.presentShot = { panel, mode in
        XCTAssertFalse(panel.isVisible)
        order.append(panel)
      }
      for screen in NSScreen.screens {
        let panel = ShotPanel(captureScreen: screen)
        let view = try canvas(app, panel: panel, scale: screen.backingScaleFactor)
        view.wantLong = action == .scroll
        if action == .recordArea {
          app.bindRecording(view, to: panel, on: screen, filter: SCContentFilter())
        }
        panel.alphaValue = 0.12
      }
      app.screenChanged()
      app.begin(action, fromShortcut: true)
      XCTAssertFalse(app.busy)
      XCTAssertEqual(order.count, NSScreen.screens.count)
      XCTAssertEqual(Set(order), Set(app.panels))
      XCTAssertTrue(order.allSatisfy { $0.alphaValue == 1 })
      for panel in app.panels {
        order.removeAll()
        app.presentCapturePanels(at: CGPoint(x: panel.frame.midX, y: panel.frame.midY))
        XCTAssertTrue(order.last === panel)
        XCTAssertTrue(panel.firstResponder === panel.contentView)
      }
    }
  }

  func testScreenshotAndRecordingWindowPickersUseFocusedScreen() async throws {
    _ = NSApplication.shared
    for recording in [false, true] {
      let app = SafeShotApp()
      defer { app.closeCapture() }
      var focused: ShotPanel?
      app.presentShot = { panel, mode in
        XCTAssertFalse(panel.isVisible)
        if mode == .editor { focused = panel }
      }
      for frame in [upper, lower] {
        let panel = ShotPanel(frame)
        let picker = WindowPicker(frame: CGRect(origin: .zero, size: frame.size))
        picker.recording = recording
        picker.windows = [.init(id: 7, rect: CGRect(x: 40, y: 55, width: 80, height: 100), name: "Test")]
        picker.hover = { [weak picker] in picker?.active = $0 }
        panel.contentView = picker
        app.panels.append(panel)
      }
      app.presentCapturePanels(at: CGPoint(x: upper.minX + 60, y: upper.maxY - 72))
      XCTAssertEqual(focused?.frame, upper)
      XCTAssertEqual((focused?.contentView as? WindowPicker)?.active, 7)
      app.presentCapturePanels(at: CGPoint(x: lower.midX, y: lower.midY))
      XCTAssertEqual(focused?.frame, lower)
    }
  }

  func testRegionRecordingUsesSelectedDisplayFilterAndLocalRect() async throws {
    _ = NSApplication.shared
    let screens = NSScreen.screens
    let screen = try XCTUnwrap(screens.last)
    let app = SafeShotApp()
    defer { app.movies.endReview(); app.closeCapture() }
    var focused: ShotPanel?
    app.presentShot = { panel, mode in
      XCTAssertFalse(panel.isVisible)
      if mode == .editor { focused = panel }
    }
    let primary = ShotPanel(CGRect(origin: lower.origin, size: CGSize(width: 800, height: 520)))
    let first = try canvas(app, panel: primary, scale: 1)
    app.bindRecording(first, to: primary, on: screens[0], filter: SCContentFilter())
    let selected = ShotPanel(captureScreen: screen)
    let second = try canvas(app, panel: selected, scale: screen.backingScaleFactor)
    let filter = SCContentFilter()
    app.bindRecording(second, to: selected, on: screen, filter: filter)
    try drag(first, from: CGPoint(x: 20, y: 30), to: CGPoint(x: 40, y: 50))
    XCTAssertEqual(app.panels.count, 2)
    XCTAssertFalse(app.movies.engaged)
    app.screenChanged()
    XCTAssertEqual(app.panels.count, 2)
    app.presentCapturePanels(at: CGPoint(x: screen.frame.midX, y: screen.frame.midY))
    XCTAssertTrue(focused === selected)
    try drag(second, from: CGPoint(x: 50, y: 40), to: CGPoint(x: 350, y: 200))
    XCTAssertTrue(app.panels.isEmpty)
    app.screenChanged()
    let target = try XCTUnwrap(app.movies.target)
    let rect = CGRect(x: 50, y: 40, width: 300, height: 160)
    XCTAssertTrue(target.filter === filter)
    XCTAssertEqual(CaptureDisplay(target.screen), CaptureDisplay(screen))
    XCTAssertEqual(target.configuration(RecordOptions()).sourceRect, rect)
    XCTAssertEqual(target.pixels, try CaptureTarget.dimensions(rect.size, scale: screen.backingScaleFactor))
    XCTAssertTrue(app.movies.canStart)
    let bar = try XCTUnwrap(focused)
    XCTAssertFalse(bar === selected)
    XCTAssertTrue(screen.visibleFrame.contains(bar.frame))
    let expected = CGRect(x: screen.frame.minX + 50, y: screen.frame.maxY - 200, width: 300, height: 160)
    XCTAssertEqual(bar.frame, RecordingLayout.toolbar(target: expected, visible: screen.visibleFrame))
  }

  func testCrosshairLoupeAndHoverStayOnlyOnActiveDisplayWhileOtherScreensDim() async throws {
    _ = NSApplication.shared
    let previousLoupe = UserDefaults.standard.object(forKey: "loupe")
    UserDefaults.standard.set(true, forKey: "loupe")
    defer {
      if let previousLoupe {
        UserDefaults.standard.set(previousLoupe, forKey: "loupe")
      } else {
        UserDefaults.standard.removeObject(forKey: "loupe")
      }
    }

    let app = SafeShotApp()
    defer { app.closeCapture() }
    app.presentShot = { panel, _ in XCTAssertFalse(panel.isVisible) }

    func uniformImage() throws -> CGImage {
      let r = try Raster(800, 520)
      r.context.setFillColor(red: 160.0 / 255.0, green: 170.0 / 255.0, blue: 185.0 / 255.0, alpha: 1)
      r.context.fill(CGRect(x: 0, y: 0, width: 800, height: 520))
      return try r.image()
    }

    let leftFrame = CGRect(x: 0, y: 0, width: 800, height: 520)
    let rightFrame = CGRect(x: 800, y: 0, width: 800, height: 520)
    let leftPanel = ShotPanel(leftFrame)
    let rightPanel = ShotPanel(rightFrame)
    let first = CanvasView(try uniformImage(), scale: 1)
    let second = CanvasView(try uniformImage(), scale: 1)
    first.windowTargets = [.fullScreen(size: leftFrame.size)]
    second.windowTargets = [.fullScreen(size: rightFrame.size)]
    first.pickWindow = { _ in }
    second.pickWindow = { _ in }
    leftPanel.contentView = first
    rightPanel.contentView = second
    app.panels = [leftPanel, rightPanel]
    app.bindSelection(first, to: leftPanel)
    app.bindSelection(second, to: rightPanel)

    func sampleMaxLuma(_ view: CanvasView, points: [(Int, Int)]) throws -> Int {
      let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
      view.cacheDisplay(in: view.bounds, to: bitmap)
      let rendered = try Raster(XCTUnwrap(bitmap.cgImage))
      let sx = CGFloat(rendered.w) / view.bounds.width
      let sy = CGFloat(rendered.h) / view.bounds.height
      return points.map { (x, y) in
        let col = min(rendered.w - 1, max(0, Int(CGFloat(x) * sx)))
        let row = min(rendered.h - 1, max(0, Int(CGFloat(y) * sy)))
        let i = (row * rendered.w + col) * 4
        return (Int(rendered.bytes[i]) + Int(rendered.bytes[i + 1]) + Int(rendered.bytes[i + 2])) / 3
      }.max() ?? 0
    }

    // 1. Pointer starts on left display: right display must be cleanly dimmed with no crosshair/loupe.
    app.presentCapturePanels(at: CGPoint(x: 220, y: 260))
    XCTAssertNotNil(first.activePointerPoint)
    XCTAssertNotNil(first.hoverTarget)
    XCTAssertNil(second.activePointerPoint)
    XCTAssertNil(second.hoverTarget)
    let rightIdleLuma = try sampleMaxLuma(second, points: [(120, 260), (400, 260), (760, 260), (400, 48)])
    XCTAssertLessThan(rightIdleLuma, 115)

    // 2. Pointer moves onto external right display at global (1080, 240); key left panel receives
    // out-of-bounds mouseMoved first (AppKit behavior) -> left panel immediately clears & dims,
    // while right panel activates crosshair & loupe at local (280, 280).
    let outOfBoundsMove = try XCTUnwrap(
      NSEvent.mouseEvent(
        with: .mouseMoved, location: CGPoint(x: 1080, y: 240), modifierFlags: [],
        timestamp: 0, windowNumber: leftPanel.windowNumber, context: nil, eventNumber: 2,
        clickCount: 0, pressure: 0))
    first.mouseMoved(with: outOfBoundsMove)
    XCTAssertNil(first.activePointerPoint)
    XCTAssertNil(first.hoverTarget)
    XCTAssertEqual(second.activePointerPoint, CGPoint(x: 280, y: 280))
    XCTAssertNotNil(second.hoverTarget)

    // Left panel must now be uniformly dimmed with zero ghost crosshair along y=280 or clamped loupe on right edge.
    let leftDimmedLuma = try sampleMaxLuma(first, points: [(100, 280), (400, 280), (700, 280), (780, 200)])
    XCTAssertLessThan(leftDimmedLuma, 115)

    // Right panel displays active crosshair line along y=280.
    let rightCrosshairLuma = try sampleMaxLuma(second, points: [(620, 279), (620, 280), (620, 281)])
    XCTAssertGreaterThan(rightCrosshairLuma, 190)
  }
}
