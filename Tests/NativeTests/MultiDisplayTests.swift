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
}
