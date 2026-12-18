import AppKit
import XCTest

@testable import SafeShot

@MainActor final class CanvasInteractionTests: XCTestCase {
  private func exercise(
    _ body: (
      CanvasView, (NSEvent.EventType, CGFloat, CGFloat) -> Void, (UInt16, String, Bool) -> Void
    ) throws -> Void
  ) throws {
    _ = NSApplication.shared
    let canvas = try CanvasView(Raster(1600, 960).image(), scale: 2)
    let panel = ShotPanel(canvas.bounds)
    panel.contentView = canvas
    defer { panel.orderOut(nil) }
    func pointer(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat) {
      let event = NSEvent.mouseEvent(
        with: type, location: canvas.convert(CGPoint(x: x, y: y), to: nil),
        modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
        windowNumber: panel.windowNumber,
        context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
      switch type {
      case .leftMouseDown: canvas.mouseDown(with: event)
      case .leftMouseDragged: canvas.mouseDragged(with: event)
      case .leftMouseUp: canvas.mouseUp(with: event)
      default: XCTFail("Unexpected event")
      }
    }
    func key(_ code: UInt16, _ text: String, _ down: Bool) {
      let e = NSEvent.keyEvent(
        with: down ? .keyDown : .keyUp, location: .zero, modifierFlags: [], timestamp: 0,
        windowNumber: panel.windowNumber, context: nil, characters: text,
        charactersIgnoringModifiers: text,
        isARepeat: false, keyCode: code)!
      if down { canvas.keyDown(with: e) } else { canvas.keyUp(with: e) }
    }
    try body(canvas, pointer, key)
  }

  func testReleasePointIsIncludedEvenWhenDragEventsAreCoalesced() async throws {
    try exercise { canvas, pointer, _ in
      pointer(.leftMouseDown, 10, 20)
      pointer(.leftMouseDragged, 150, 160)
      pointer(.leftMouseUp, 200, 180)
      XCTAssertEqual(canvas.crop, CGRect(x: 10, y: 20, width: 190, height: 160))
      canvas.controls.tool = .mask
      pointer(.leftMouseDown, 25, 30)
      pointer(.leftMouseDragged, 55, 60)
      XCTAssertThrowsError(try canvas.result())
      pointer(.leftMouseUp, 127.5, 98.5)
      XCTAssertEqual(canvas.marks.last?.box.maxX, 127.5)
      let output = try Raster(canvas.result().image)
      XCTAssertEqual(output.bytes[((157 - 1) * output.w + 234) * 4 + 3], 255)
      canvas.history(false)
      pointer(.leftMouseDown, 146, 97)
      pointer(.leftMouseUp, 55, 73)
      XCTAssertEqual(canvas.marks.last?.box, CGRect(x: 55, y: 73, width: 91, height: 24))
    }
  }

  func testSizeBadgeAvoidsToolbarAfterTab() async throws {
    try exercise { canvas, pointer, key in
      pointer(.leftMouseDown, 46, 36)
      pointer(.leftMouseUp, 750, 322)
      canvas.choose(.mask)
      let original = CGRect(x: 46, y: 4, width: 190, height: 25)
      XCTAssertEqual(canvas.badgeFrame(original), original)
      key(48, "\t", true)
      let moved = canvas.badgeFrame(original)
      XCTAssertGreaterThan(moved.minY, canvas.crop.maxY)
      XCTAssertTrue(canvas.bounds.contains(moved))
      key(48, "\t", true)
      XCTAssertEqual(canvas.badgeFrame(original), original)
    }
  }

  func testHoverTabClickAndDragUseSeparateTargets() async throws {
    try exercise { c, pointer, key in
      c.windowTargets = [
        .init(id: 7, rect: CGRect(x: 25, y: 20, width: 240, height: 150), name: "Front"),
        .init(id: 8, rect: CGRect(x: -60, y: 0, width: 500, height: 400), name: "Back"),
      ]
      var picked = [CGWindowID]()
      c.pickWindow = { picked.append($0) }
      c.trackWindow(at: .init(x: 60, y: 50))
      XCTAssertEqual(c.hoverTarget?.id, 7)
      XCTAssertTrue(c.crop.isEmpty)
      key(48, "\t", true)
      XCTAssertEqual(c.hoverTarget?.id, 8)
      pointer(.leftMouseDown, 60, 50)
      XCTAssertTrue(picked.isEmpty)
      pointer(.leftMouseUp, 62, 51)
      XCTAssertEqual(picked, [8])
      c.trackWindow(at: .init(x: 80, y: 56))
      key(36, "\r", true)
      XCTAssertEqual(picked, [8, 7])
      pointer(.leftMouseDown, 80, 56)
      pointer(.leftMouseDragged, 150, 120)
      XCTAssertNil(c.hoverTarget)
      pointer(.leftMouseUp, 80, 56)
      XCTAssertEqual(picked, [8, 7])
      pointer(.leftMouseDown, 50, 30)
      pointer(.leftMouseUp, 260, 190)
      XCTAssertEqual(c.crop, CGRect(x: 50, y: 30, width: 210, height: 160))
      XCTAssertEqual(picked, [8, 7])
      XCTAssertNil(c.hoverTarget)
      key(48, "\t", true)
      XCTAssertEqual(picked, [8, 7])
    }
  }

  func testAreaReleaseFinishesWithoutSelectingAnEditingTool() async throws {
    try exercise { canvas, pointer, _ in
      canvas.completeOnRelease = true
      var events = [Output]()
      canvas.output = { events.append($0) }
      pointer(.leftMouseDown, 16, 24)
      pointer(.leftMouseUp, 17, 24)
      XCTAssertTrue(events.isEmpty)
      pointer(.leftMouseDown, 110, 180)
      pointer(.leftMouseUp, 10, 20)
      XCTAssertEqual(events, [.capture])
      XCTAssertEqual(try canvas.result().image.width, 200)
    }
  }

  func testDragResizeStyleUndoAndDeleteWithoutSwitchingTools() async throws {
    try exercise { c, pointer, key in
      c.crop = c.bounds
      c.controls.tool = .rect
      func drag(_ x: CGFloat, _ y: CGFloat, _ endX: CGFloat, _ endY: CGFloat) {
        pointer(.leftMouseDown, x, y)
        pointer(.leftMouseUp, endX, endY)
      }
      drag(40, 50, 160, 130)
      XCTAssertEqual(c.controls.selection, .rect)
      drag(100, 90, 130, 100)
      XCTAssertEqual(c.marks.count, 1)
      XCTAssertEqual(c.marks[0].box.origin, CGPoint(x: 70, y: 60))
      drag(190, 140, 200, 190)
      XCTAssertEqual(c.marks[0].box.size, CGSize(width: 130, height: 130))
      c.controls.color = 3
      c.controls.change?()
      XCTAssertEqual(c.marks[0].color, c.controls.inks[3])
      c.history(false)
      c.history(false)
      XCTAssertEqual(c.marks[0].box.size, CGSize(width: 120, height: 80))
      c.choose(.arrow)
      drag(260, 50, 360, 150)
      drag(310, 100, 340, 130)
      XCTAssertEqual(c.marks.last?.points.first, CGPoint(x: 290, y: 80))
      drag(390, 180, 410, 160)
      XCTAssertEqual(c.marks.last?.points.last, CGPoint(x: 410, y: 160))
      drag(100, 60, 125, 85)
      XCTAssertEqual(c.controls.selection, .rect)
      XCTAssertEqual(c.marks.count, 2)
      key(51, "", true)
      XCTAssertEqual(c.marks.map(\.tool), [.arrow])
    }
  }

  func testPreviewLayersStayEditableButNeverRetainAMaskedSource() async throws {
    let c = try CanvasView(Raster(800, 600).image(), scale: 2, fixed: true)
    let points = [CGPoint(x: 5, y: 7), CGPoint(x: 105, y: 90)]
    c.commit(Mark(tool: .rect, points: points, width: 3, color: .red))
    let layers = try XCTUnwrap(c.previewLayers)
    let reopened = CanvasView(layers.image, scale: layers.scale, fixed: true)
    reopened.restore(layers.marks)
    XCTAssertEqual(reopened.marks, c.marks)
    XCTAssertFalse(reopened.controls.undo)
    c.commit(Mark(tool: .mask, points: points, width: 3, color: .red))
    XCTAssertNil(c.previewLayers)
  }

  func testSpaceRepositionsDraftAndKeepsResizing() async throws {
    try exercise { canvas, pointer, key in
      pointer(.leftMouseDown, 30, 40)
      pointer(.leftMouseDragged, 200, 140)
      key(49, " ", true)
      pointer(.leftMouseDragged, 230, 150)
      XCTAssertEqual(canvas.crop, CGRect(x: 60, y: 50, width: 170, height: 100))
      key(49, " ", false)
      pointer(.leftMouseDragged, 300, 170)
      pointer(.leftMouseUp, 300, 170)
      XCTAssertEqual(canvas.crop, CGRect(x: 60, y: 50, width: 240, height: 120))
      key(124, "", true)
      XCTAssertEqual(canvas.crop.minX, 60.5)
      let image = try canvas.result().image
      XCTAssertEqual(image.width, 480)
      XCTAssertEqual(image.height, 240)
    }
  }
}
