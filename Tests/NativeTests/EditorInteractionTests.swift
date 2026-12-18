import AppKit
import SwiftUI
import XCTest

@testable import SafeShot

@MainActor final class EditorInteractionTests: XCTestCase {
  // Intercept window drags before AppKit starts tracking real pointer events.
  private final class DragProbe: NSWindow {
    var drags = 0
    override func performDrag(with event: NSEvent) { drags += 1 }
  }

  func testDragBackgroundMovesWindowWhileMarksAndDrawingKeepPriority() async throws {
    _ = NSApplication.shared
    let canvas = try CanvasView(Raster(800, 580).image(), scale: 2, fixed: true)
    let panel = DragProbe(
      contentRect: canvas.bounds, styleMask: .borderless, backing: .buffered, defer: false)
    panel.contentView = canvas
    func drag(_ x: CGFloat, _ y: CGFloat, _ endX: CGFloat, _ endY: CGFloat) {
      func event(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat) -> NSEvent {
        NSEvent.mouseEvent(
          with: type, location: canvas.convert(CGPoint(x: x, y: y), to: nil),
          modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
          windowNumber: panel.windowNumber,
          context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
      }
      canvas.mouseDown(with: event(.leftMouseDown, x, y))
      canvas.mouseUp(with: event(.leftMouseUp, endX, endY))
    }
    drag(45, 60, 100, 130)
    XCTAssertEqual(panel.drags, 1)
    XCTAssertTrue(canvas.marks.isEmpty)
    XCTAssertEqual(canvas.crop, canvas.bounds)

    canvas.controls.tool = .rect
    drag(40, 50, 140, 120)
    canvas.controls.tool = .select
    drag(80, 80, 100, 90)
    XCTAssertEqual(canvas.marks.first?.box, CGRect(x: 60, y: 60, width: 100, height: 70))
    drag(160, 130, 220, 190)
    XCTAssertEqual(canvas.marks.first?.box, CGRect(x: 60, y: 60, width: 160, height: 130))
    XCTAssertEqual(panel.drags, 1)
    drag(300, 240, 350, 260)
    XCTAssertEqual(panel.drags, 2)
    XCTAssertNil(canvas.controls.selection)
    canvas.controls.tool = .mask
    drag(45, 60, 100, 130)
    XCTAssertEqual(canvas.marks.last?.tool, .mask)
    XCTAssertEqual(panel.drags, 2)
    XCTAssertFalse(panel.isVisible)
  }

  func testHistoryAndZoomShortcutsWithSingleToolbar() async throws {
    _ = NSApplication.shared
    let canvas = try CanvasView(Raster(800, 580).image(), scale: 2, fixed: true)
    let layout = EditorLayout(
      image: canvas.bounds.size, available: CGRect(x: 0, y: 0, width: 1024, height: 720))
    let panel = layout.makePanel(for: canvas)
    let scroller = try XCTUnwrap(canvas.enclosingScrollView)
    func command(_ key: String, code: UInt16, shift: Bool = false) throws {
      let event = try XCTUnwrap(
        NSEvent.keyEvent(
          with: .keyDown, location: .zero, modifierFlags: shift ? [.command, .shift] : .command,
          timestamp: 0, windowNumber: panel.windowNumber, context: nil, characters: key,
          charactersIgnoringModifiers: key, isARepeat: false, keyCode: code))
      canvas.keyDown(with: event)
    }
    let mark = Mark(
      tool: .highlight, points: [.zero, CGPoint(x: 60, y: 30)], width: 3, color: .red)
    canvas.commit(mark)
    try command("z", code: 6)
    XCTAssertTrue(canvas.marks.isEmpty)
    try command("Z", code: 6, shift: true)
    XCTAssertEqual(canvas.marks, [mark])
    let initial = scroller.magnification
    try command("=", code: 24)
    XCTAssertGreaterThan(scroller.magnification, initial)
    try command("-", code: 27)
    XCTAssertEqual(scroller.magnification, initial, accuracy: 0.001)
    XCTAssertFalse(panel.isVisible)
  }

  func testFirstLayoutIsBorderlessAndFittedBeforeDisplay() async throws {
    _ = NSApplication.shared
    let available = CGRect(x: 0, y: 0, width: 1050, height: 730)
    for (width, height) in [(401, 241), (2423, 1597), (901, 4201)] {
      let canvas = try CanvasView(Raster(width, height).image(), scale: 2, fixed: true)
      let displayScale = try XCTUnwrap(NSScreen.main?.backingScaleFactor)
      let layout = EditorLayout(
        image: canvas.bounds.size, available: available, displayScale: displayScale)
      let panel = layout.makePanel(for: canvas)
      let scroll = try XCTUnwrap(canvas.enclosingScrollView)
      let clip = scroll.contentView
      XCTAssertFalse(panel.isVisible)
      XCTAssertFalse(panel.hasShadow)
      XCTAssertFalse(panel.isOpaque)
      XCTAssertFalse(scroll.drawsBackground)
      XCTAssertFalse(clip.drawsBackground)
      XCTAssertEqual(scroll.borderType, .noBorder)
      XCTAssertEqual(scroll.focusRingType, .none)
      XCTAssertEqual(clip.focusRingType, .none)
      XCTAssertEqual(canvas.focusRingType, .none)
      XCTAssertTrue(panel.firstResponder === canvas)
      XCTAssertEqual(scroll.magnification, layout.zoom, accuracy: 0.0001)
      XCTAssertEqual(scroll.frame, layout.viewport)
      let views = try XCTUnwrap(panel.contentView).subviews
      let toolbars = views.compactMap { $0 as? NSHostingView<Toolbar> }
      XCTAssertEqual(toolbars.count, 1)
      let bottom = try XCTUnwrap(toolbars.first)
      XCTAssertTrue(bottom.rootView.c === canvas.controls)
      XCTAssertEqual(bottom.frame, layout.annotationBar)
      XCTAssertLessThanOrEqual(bottom.frame.maxY, scroll.frame.minY)
      let visible = clip.documentVisibleRect
      XCTAssertEqual(visible.minY, 0, accuracy: 0.01)
      XCTAssertEqual(visible.minX, 0, accuracy: 0.01)
      func assertFitted(_ viewport: CGFloat, _ image: CGFloat) {
        let excessPixels = (viewport - image) * layout.zoom * displayScale
        XCTAssertGreaterThanOrEqual(excessPixels, -0.001)
        XCTAssertLessThan(excessPixels, 1)
      }
      assertFitted(visible.width, canvas.bounds.width)
      if height > 3 * width {
        XCTAssertLessThan(visible.height, canvas.bounds.height)
      } else {
        assertFitted(visible.height, canvas.bounds.height)
      }
      canvas.controls.tool = .mask
      panel.contentView?.layoutSubtreeIfNeeded()
      XCTAssertEqual(scroll.frame, layout.viewport)
      XCTAssertEqual(bottom.frame, layout.annotationBar)
      XCTAssertEqual(visible, clip.documentVisibleRect)
    }
  }

  func testFirstPaintKeepsAllFourImageEdges() async throws {
    _ = NSApplication.shared
    let raster = try Raster(420, 220)
    raster.context.setFillColor(gray: 1, alpha: 1)
    raster.context.fill(CGRect(x: 0, y: 0, width: raster.w, height: raster.h))
    let canvas = try CanvasView(raster.image(), scale: 2, fixed: true)
    let layout = EditorLayout(
      image: canvas.bounds.size,
      available: CGRect(x: 0, y: 0, width: 1050, height: 730))
    let panel = layout.makePanel(for: canvas)
    let scroll = try XCTUnwrap(canvas.enclosingScrollView)
    let bitmap = try XCTUnwrap(scroll.bitmapImageRepForCachingDisplay(in: scroll.bounds))
    scroll.cacheDisplay(in: scroll.bounds, to: bitmap)
    let pixels = try Raster(XCTUnwrap(bitmap.cgImage))
    func isWhite(_ x: Int, _ y: Int) -> Bool {
      let offset = 4 * (y * pixels.w + x)
      return (0..<4).allSatisfy { pixels.bytes[offset + $0] >= 253 }
    }
    for y in [0, pixels.h - 1] {
      XCTAssertTrue((0..<pixels.w).allSatisfy { isWhite($0, y) }, "row \(y)")
    }
    for x in [0, pixels.w - 1] {
      XCTAssertTrue((0..<pixels.h).allSatisfy { isWhite(x, $0) }, "column \(x)")
    }
    XCTAssertFalse(panel.isVisible)
  }

  func testShadowFadesOutsideImageAndTracksZoomWithoutChangingExports() async throws {
    _ = NSApplication.shared
    let canvas = try CanvasView(Raster(420, 220).image(), scale: 2, fixed: true)
    let original = try canvas.result().png
    let layout = EditorLayout(
      image: canvas.bounds.size, available: CGRect(x: 0, y: 0, width: 1050, height: 730))
    let panel = layout.makePanel(for: canvas)
    let scroll = try XCTUnwrap(canvas.enclosingScrollView)
    let shadow = try XCTUnwrap(panel.contentView?.subviews.compactMap { $0 as? EditorShadow }.first)
    XCTAssertNil(shadow.hitTest(layout.viewport.origin))
    for zoom in [CGFloat(1), 0.5, 2] {
      scroll.magnification = zoom
      panel.contentView?.layoutSubtreeIfNeeded()
      let frame = layout.viewport.intersection(shadow.convert(canvas.bounds, from: canvas))
      let bitmap = try XCTUnwrap(shadow.bitmapImageRepForCachingDisplay(in: shadow.bounds))
      shadow.cacheDisplay(in: shadow.bounds, to: bitmap)
      let pixels = try Raster(XCTUnwrap(bitmap.cgImage))
      func alpha(_ x: CGFloat, _ y: CGFloat) -> Int {
        let col = Int(x * CGFloat(pixels.w) / shadow.bounds.width)
        let row = Int((shadow.bounds.height - y) * CGFloat(pixels.h) / shadow.bounds.height)
        return Int(pixels.bytes[(row * pixels.w + col) * 4 + 3])
      }
      let near = alpha(frame.minX - 1, frame.midY)
      let far = alpha(frame.minX - 10, frame.midY)
      let top = alpha(frame.midX, frame.maxY + 1)
      let bottom = alpha(frame.midX, frame.minY - 1)
      print("Editor shadow @\(zoom) near \(near), far \(far), top \(top), bottom \(bottom)")
      XCTAssertGreaterThan(near, far)
      XCTAssertGreaterThan(far, 0)
      XCTAssertGreaterThan(bottom, top)
      XCTAssertGreaterThan(top, 0)
      XCTAssertLessThanOrEqual(alpha(frame.minX - 23, frame.midY), 2)
      XCTAssertEqual(alpha(frame.midX, frame.midY), 0)
      XCTAssertEqual(alpha(frame.midX, layout.annotationBar.midY), 0)
      XCTAssertLessThanOrEqual(alpha(frame.midX, layout.panel.height - 1), 2)
      XCTAssertEqual(try canvas.result().png, original)
    }
    XCTAssertFalse(panel.isVisible)
  }

  func testRetinaHalfPointDoesNotClipTrailingEdges() async {
    _ = NSApplication.shared
    let clip = CenterClipView(frame: CGRect(x: 0, y: 0, width: 201, height: 121))
    let doc = NSView(frame: CGRect(x: 0, y: 0, width: 200.5, height: 120.5))
    clip.documentView = doc
    let visible = clip.constrainBoundsRect(clip.bounds)
    XCTAssertTrue(visible.contains(doc.frame), "Visible \(visible), image \(doc.frame)")
  }
}
