#if DEBUG
  import AppKit
  import Carbon.HIToolbox
  import SwiftUI
  import XCTest

  @testable import SafeShot

  @MainActor final class SelectionTests: XCTestCase {
    // Use real hidden canvas panels, synthetic pixels and an isolated pasteboard.
    @MainActor private final class Fixture {
      let app = SafeShotApp()
      let board = NSPasteboard.withUniqueName()
      let panel: ShotPanel
      let canvas: CanvasView
      let screen: NSScreen

      init() throws {
        _ = NSApplication.shared
        screen = try XCTUnwrap(NSScreen.main)
        let r = try Raster(1600, 1080)
        r.context.setFillColor(gray: 1, alpha: 1)
        r.context.fill(CGRect(x: 0, y: 0, width: 1600, height: 1080))
        r.context.setFillColor(red: 0.1, green: 0.35, blue: 0.95, alpha: 1)
        r.context.fill(CGRect(x: 800, y: 0, width: 800, height: 1080))
        let image = try r.image()
        canvas = CanvasView(image, scale: 2)
        panel = ShotPanel(CGRect(origin: screen.visibleFrame.origin, size: canvas.bounds.size))
        panel.contentView = canvas
        app.panels = [panel]
        app.reviewClipboard = board
        app.presentShot = { panel, _ in XCTAssertFalse(panel.isVisible) }
        app.connect(canvas) { [screen] area in
          ScrollSource(screen: screen, area: area) {
            try Raster.render(image, crop: area, scale: 2, marks: [])
          }
        }
      }

      func finish() {
        app.scrolling?.end(false)
        app.closeCapture()
        app.clearQuick()
        board.releaseGlobally()
      }

      func drag(_ x: CGFloat, _ y: CGFloat, _ u: CGFloat, _ v: CGFloat) throws {
        func event(_ type: NSEvent.EventType, _ i: CGFloat, _ j: CGFloat) throws -> NSEvent {
          try XCTUnwrap(
            NSEvent.mouseEvent(
              with: type, location: canvas.convert(CGPoint(x: i, y: j), to: nil),
              modifierFlags: [], timestamp: 0, windowNumber: panel.windowNumber,
              context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        }
        canvas.mouseDown(with: try event(.leftMouseDown, x, y))
        canvas.mouseDragged(with: try event(.leftMouseDragged, (x + u) / 2, (y + v) / 2))
        canvas.mouseUp(with: try event(.leftMouseUp, u, v))
      }
    }

    func testDimAndMoveChangePixelsOnlyOnConfirmation() async throws {
      let f = try Fixture()
      defer { f.finish() }
      let c = f.canvas
      let untouched = f.board.changeCount
      try f.drag(80, 120, 280, 340)
      XCTAssertFalse(c.completeOnRelease)
      XCTAssertFalse(c.fixed)
      XCTAssertNil(f.app.quick)
      XCTAssertNil(f.app.editor)
      XCTAssertEqual(c.crop, CGRect(x: 80, y: 120, width: 200, height: 220))
      let toolbars = c.subviews.compactMap { $0 as? NSHostingView<Toolbar> }
      XCTAssertEqual(toolbars.count, 1)
      let bottom = try XCTUnwrap(toolbars.first)
      XCTAssertFalse(bottom.isHidden)
      XCTAssertTrue(bottom.rootView.c === c.controls)
      XCTAssertGreaterThan(bottom.frame.minY, c.crop.maxY)
      XCTAssertTrue(c.controls.scroll)
      c.layoutSubtreeIfNeeded()
      let bitmap = try XCTUnwrap(c.bitmapImageRepForCachingDisplay(in: c.bounds))
      c.cacheDisplay(in: c.bounds, to: bitmap)
      let pixels = try Raster(XCTUnwrap(bitmap.cgImage))
      func value(_ x: Int) -> UInt8 {
        pixels.bytes[4 * ((pixels.h / 2) * pixels.w + x * pixels.w / 800)]
      }
      XCTAssertGreaterThan(value(150), 245)
      XCTAssertLessThan(value(22), 180)
      XCTAssertGreaterThan(value(22), 90)
      let first = try c.result().png
      let frame = f.panel.frame
      try f.drag(180, 220, 550, 240)
      XCTAssertEqual(c.crop, CGRect(x: 450, y: 140, width: 200, height: 220))
      XCTAssertEqual(f.panel.frame, frame)
      XCTAssertNotEqual(first, try c.result().png)
      try f.drag(650, 184, 703, 197)  // Right edge, well away from the center handle.
      try f.drag(703, 360, 720, 378)
      XCTAssertEqual(c.crop, CGRect(x: 450, y: 140, width: 270, height: 238))
      XCTAssertTrue(c.bounds.contains(bottom.frame))
      XCTAssertEqual(f.board.changeCount, untouched)
      let expected = try SafeImage(source: c.source, crop: c.crop, scale: 2, marks: [])
      let enter = try XCTUnwrap(
        NSEvent.keyEvent(
          with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
          windowNumber: f.panel.windowNumber,
          context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false,
          keyCode: 36))
      c.keyDown(with: enter)
      XCTAssertEqual(f.board.data(forType: .png), expected.png)
      XCTAssertTrue(f.app.panels.isEmpty)
      XCTAssertNotNil(f.app.quick)
    }

    func testPinUsesFinalPositionAndCroppedEditableLayers() async throws {
      let f = try Fixture()
      defer { f.finish() }
      let c = f.canvas
      try f.drag(112, 120, 344, 320)
      try f.drag(220, 218, 300, 252)
      let center = f.panel.convertToScreen(c.convert(c.crop, to: nil))
      c.commit(
        Mark(
          tool: .rect, points: [CGPoint(x: 209, y: 180), CGPoint(x: 344, y: 260)], width: 3,
          color: .red))
      let expected = try c.result()
      c.controls.action?(.pin)
      let pin = try XCTUnwrap(f.app.pins.values.first)
      let view = try XCTUnwrap(pin.contentView as? PinnedImage)
      XCTAssertEqual(pin.frame.midX, center.midX, accuracy: 1)
      XCTAssertEqual(pin.frame.midY, center.midY, accuracy: 1)
      XCTAssertEqual(f.board.data(forType: .png), expected.png)
      XCTAssertEqual(view.layers?.image.width, expected.image.width)
      XCTAssertEqual(view.layers?.image.height, expected.image.height)
      XCTAssertEqual(view.layers?.marks.first?.points.first, CGPoint(x: 17, y: 26))
      view.edit?()
      let content = try XCTUnwrap(f.app.editor?.contentView)
      let scroll = try XCTUnwrap(content.subviews.compactMap { $0 as? NSScrollView }.first)
      let reopened = try XCTUnwrap(scroll.documentView as? CanvasView)
      XCTAssertEqual(try reopened.result().png, expected.png)
      reopened.controls.action?(.cancel)
      view.close?()
    }

    func testWindowIsIsolatedUntilMovedAndScrollCancelRestoresFinalCrop() async throws {
      let f = try Fixture()
      defer { f.finish() }
      let c = f.canvas
      let untouched = f.board.changeCount
      let area = CGRect(x: 85, y: 120, width: 210, height: 150)
      let r = try Raster(420, 300)
      r.context.setFillColor(gray: 0.13, alpha: 1)
      r.context.fill(CGRect(x: 0, y: 0, width: r.w, height: r.h))
      let isolated = try r.image()
      c.selectWindow(isolated, source: ScrollSource(screen: f.screen, area: area) { isolated })
      XCTAssertTrue(c.lockedCrop)
      XCTAssertTrue(c.locked)
      let expected = try Raster.png(isolated)
      XCTAssertEqual(try c.result().png, expected)
      XCTAssertNotNil(c.selectedWindow)
      // Locked window capture must not be dragged or moved off the selected window.
      try f.drag(133, 167, 183, 194)
      XCTAssertNotNil(c.selectedWindow)
      XCTAssertEqual(c.crop, area)
      XCTAssertEqual(try c.result().png, expected)
      f.app.begin(.scroll, fromShortcut: true)
      let session = try XCTUnwrap(f.app.scrolling)
      XCTAssertEqual(session.source.area, c.crop)
      for _ in 0..<100 where !session.status.ready { try await Task.sleep(for: .milliseconds(10)) }
      XCTAssertTrue(session.status.ready)
      let first = try await session.worker.finish()
      XCTAssertEqual(try Raster.png(XCTUnwrap(first)), expected)
      session.end(false)
      XCTAssertTrue(f.app.panels.first === f.panel)
      XCTAssertEqual(try c.result().png, expected)
      c.commit(
        Mark(
          tool: .mask, points: [CGPoint(x: 160, y: 192), CGPoint(x: 210, y: 215)], width: 3,
          color: .red))
      XCTAssertNil(c.previewLayers)
      XCTAssertFalse(c.canStartScroll)
      c.controls.action?(.cancel)
      XCTAssertEqual(f.board.changeCount, untouched)
    }

    func testScrollHotKeysExitOrFinishWithoutPanelFocus() async throws {
      let f = try Fixture()
      defer { f.finish() }
      let keys = f.app.keys.scrollKeys
      var active = [ScrollKey: EventHotKeyID]()
      keys.register = { key, id in
        XCTAssertNil(active[key])
        active[key] = id
        return { active[key] = nil }
      }
      let untouched = f.board.changeCount
      try f.drag(80, 130, 390, 365)
      f.app.begin(.scroll, fromShortcut: true)
      let session = try XCTUnwrap(f.app.scrolling)
      XCTAssertFalse(session.panel.isKeyWindow)
      XCTAssertFalse(session.status.panelKeysOnly)
      XCTAssertEqual(Set(active.keys), Set(ScrollKey.allCases))
      let oldEnter = try XCTUnwrap(active[.enter])
      let escape = try XCTUnwrap(active[.escape])
      XCTAssertFalse(keys.handle(EventHotKeyID(signature: 0x5353_4854, id: escape.id)))
      XCTAssertTrue(keys.handle(escape))
      XCTAssertTrue(active.isEmpty)
      XCTAssertTrue(session.ended)
      XCTAssertNil(f.app.scrolling)
      XCTAssertNil(f.app.editor)
      XCTAssertTrue(f.app.panels.isEmpty)
      XCTAssertEqual(f.board.changeCount, untouched)
      XCTAssertFalse(keys.handle(escape))

      // A key queued just before cancellation must never complete a later capture.
      f.app.panels = [f.panel]
      let expected = try f.canvas.result().png
      f.app.begin(.scroll, fromShortcut: true)
      let next = try XCTUnwrap(f.app.scrolling)
      XCTAssertFalse(keys.handle(oldEnter))
      XCTAssertFalse(next.ended)
      for _ in 0..<100 where !next.status.ready { try await Task.sleep(for: .milliseconds(10)) }
      XCTAssertTrue(next.status.ready)
      let enter = try XCTUnwrap(active[.enter])
      XCTAssertTrue(keys.handle(enter))
      XCTAssertTrue(active.isEmpty, "Release before encoding or showing the editor")
      XCTAssertFalse(keys.handle(enter))
      for _ in 0..<100 where f.app.scrolling != nil { try await Task.sleep(for: .milliseconds(10)) }
      XCTAssertNil(f.app.scrolling)
      XCTAssertEqual(f.board.data(forType: .png), expected)
      XCTAssertNotNil(f.app.editor)
    }

    func testLocalScrollCommandsAndEarlyKeypadEnter() async throws {
      let f = try Fixture()
      defer { f.finish() }
      var registered = Set<ScrollKey>()
      f.app.keys.scrollKeys.register = { key, _ in
        guard key != .keypadEnter else { return nil }
        registered.insert(key)
        return { registered.remove(key) }
      }
      try f.drag(80, 130, 390, 365)
      f.app.begin(.scroll, fromShortcut: true)
      let session = try XCTUnwrap(f.app.scrolling)
      XCTAssertTrue(session.status.panelKeysOnly)
      let original = try f.canvas.result().png
      func key(_ code: UInt16, _ flags: NSEvent.ModifierFlags = [], repeats: Bool = false) throws
        -> NSEvent
      {
        try XCTUnwrap(
          NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
            windowNumber: session.panel.windowNumber, context: nil, characters: "\r",
            charactersIgnoringModifiers: "\r", isARepeat: repeats, keyCode: code))
      }
      XCTAssertNil(ScrollKey(event: try key(36, .command)))
      XCTAssertNil(ScrollKey(event: try key(53, .option)))
      XCTAssertNil(ScrollKey(event: try key(49)))
      XCTAssertEqual(ScrollKey(event: try key(36)), .enter)
      session.panel.sendEvent(try key(53, repeats: true))
      XCTAssertFalse(session.ended)
      XCTAssertFalse(session.status.ready)
      session.panel.sendEvent(try key(76, .numericPad))
      for _ in 0..<100 where f.app.scrolling != nil { try await Task.sleep(for: .milliseconds(10)) }
      XCTAssertNil(f.app.scrolling)
      XCTAssertTrue(registered.isEmpty)
      XCTAssertEqual(f.board.data(forType: .png), original)
    }

    func testLocalEscapeCancelsWithoutClipboardAndBackKeepsSelection() async throws {
      let f = try Fixture()
      defer { f.finish() }
      let count = f.board.changeCount
      try f.drag(100, 135, 360, 320)
      f.app.begin(.scroll, fromShortcut: true)
      let first = try XCTUnwrap(f.app.scrolling)
      let bar = try XCTUnwrap(first.panel.contentView as? NSHostingView<ScrollBarView>)
      XCTAssertEqual(bar.rootView.backTitle, "返回选区")
      bar.rootView.cancel()
      XCTAssertTrue(f.app.panels.first === f.panel)
      f.app.begin(.scroll, fromShortcut: true)
      let session = try XCTUnwrap(f.app.scrolling)
      let event = try XCTUnwrap(
        NSEvent.keyEvent(
          with: .keyDown, location: .zero, modifierFlags: [],
          timestamp: 0, windowNumber: session.panel.windowNumber, context: nil,
          characters: "\u{1b}",
          charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
      session.panel.sendEvent(event)
      XCTAssertNil(f.app.scrolling)
      XCTAssertTrue(f.app.panels.isEmpty)
      XCTAssertNil(f.app.editor)
      XCTAssertEqual(f.board.changeCount, count)
    }

    func testUnifiedToolbarFitsAndMovesAtScreenEdges() async throws {
      _ = NSApplication.shared
      for width in [400.0, 800.0, 1600.0] {
        let s = CGRect(x: 0, y: 32, width: width, height: 618)
        let controls = Controls()
        controls.compact = width < EditorLayout.toolWidth
        controls.scroll = true
        for tool in Tool.allCases {
          controls.tool = tool
          let tools = NSHostingView(rootView: Toolbar(c: controls)).fittingSize
          for area in [
            CGRect(x: 0, y: 12, width: 150, height: 170),
            CGRect(x: width - 160, y: 480, width: 160, height: 175), s,
          ] {
            for flipped in [false, true] {
              let bars = SelectionLayout(
                crop: area, bounds: s, expanded: tool != .select, flipped: flipped)
              XCTAssertTrue(s.contains(bars.tools))
              if area == s {
                XCTAssertFalse(bars.tools.contains(CGPoint(x: s.midX, y: s.minY + 1)))
                XCTAssertFalse(bars.tools.contains(CGPoint(x: s.midX, y: s.maxY - 1)))
                XCTAssertEqual(bars.tools.midY < s.midY, flipped)
              } else if !flipped {
                XCTAssertFalse(area.intersects(bars.tools))
                XCTAssertEqual(bars.tools.minY > area.maxY, area.midY < s.midY)
              }
              XCTAssertLessThanOrEqual(tools.width, bars.tools.width)
              XCTAssertLessThanOrEqual(tools.height, bars.tools.height)
            }
          }
        }
      }
    }
  }
#endif
