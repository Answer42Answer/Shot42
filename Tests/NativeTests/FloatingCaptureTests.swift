#if DEBUG
  import AppKit
  import XCTest

  @testable import SafeShot

  @MainActor final class FloatingCaptureTests: XCTestCase {
    private func canvas(_ app: SafeShotApp) throws -> CanvasView {
      let content = try XCTUnwrap(app.editor?.contentView)
      let scroll = try XCTUnwrap(content.subviews.compactMap { $0 as? NSScrollView }.first)
      return try XCTUnwrap(scroll.documentView as? CanvasView)
    }

    private func waitUntil(_ done: () -> Bool) async throws {
      let deadline = Date().addingTimeInterval(3)
      while !done(), Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
      XCTAssertTrue(done())
    }

    func testLiveShadeMatchesStillSelectionAndLeavesEveryCapturedPixelClear() async throws {
      _ = NSApplication.shared
      let size = CGSize(width: 320, height: 240)
      let panel = ShotPanel(CGRect(origin: .zero, size: size))
      for area in [
        CGRect(x: 40, y: 20, width: 200, height: 120),
        CGRect(x: -28, y: 80, width: 140, height: 192),
        CGRect(origin: .zero, size: size),
      ] {
        let view = CaptureShade(size: size, opening: area)
        panel.contentView = view
        let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let raster = try Raster(XCTUnwrap(bitmap.cgImage))
        let scale = CGFloat(raster.w) / size.width
        var clear = true
        var dimmed = true
        let outer = area.insetBy(dx: -2, dy: -2)
        for y in 0..<raster.h {
          for x in 0..<raster.w {
            let point = CGPoint(x: (CGFloat(x) + 0.5) / scale, y: (CGFloat(y) + 0.5) / scale)
            let alpha = raster.bytes[4 * (y * raster.w + x) + 3]
            if area.contains(point) {
              if alpha != 0 { clear = false }
            } else if !outer.contains(point), !(114...116).contains(alpha) {
              dimmed = false
            }
          }
        }
        XCTAssertTrue(clear, "The scrolling opening must be completely transparent")
        XCTAssertTrue(dimmed, "The surrounding area must match the 45% still selection shade")
      }
      XCTAssertFalse(panel.isVisible)
    }

    func testFloatingCaptureContinuesFromFirstPixelsAndCancelRestoresEditor() async throws {
      _ = NSApplication.shared
      let screen = try XCTUnwrap(NSScreen.main)
      let app = SafeShotApp()
      let board = NSPasteboard.withUniqueName()
      app.reviewClipboard = board
      var shown = [ObjectIdentifier]()
      app.presentShot = { panel, mode in
        XCTAssertFalse(panel.isVisible)
        if mode == .editor { shown.append(ObjectIdentifier(panel)) }
      }
      defer {
        app.scrolling?.end(false)
        app.closeCapture()
        app.clearQuick()
        board.releaseGlobally()
      }

      // The first sample available from the "live" source is already 64 rows down.
      let page = try Raster(320, 360)
      var state: UInt32 = 37
      for i in 0..<(page.w * page.h) {
        state = state &* 1_664_525 &+ 1_013_904_223
        for channel in 0..<3 { page.bytes[4 * i + channel] = UInt8(state >> 24) }
        page.bytes[4 * i + 3] = 255
      }
      let image = try page.image()
      let crop = CGRect(x: 40, y: 46, width: 224, height: 216)
      let next = try XCTUnwrap(image.cropping(to: crop.offsetBy(dx: 0, dy: 64)))
      var reads = 0
      let source = ScrollSource(screen: screen, area: crop) {
        reads += 1
        return next
      }
      app.busy = true  // Window and full-screen capture tasks have not yet returned.
      app.completeCapture(image, crop: crop, on: screen, source: source)
      app.busy = false
      let original = try XCTUnwrap(app.editor)
      let c = try canvas(app)
      XCTAssertNil(app.quick)
      XCTAssertNil(app.dismiss)
      XCTAssertTrue(c.controls.scroll)
      XCTAssertTrue(c.fixed)
      XCTAssertEqual(c.source.width, 224)
      XCTAssertEqual(c.source.height, 216)
      XCTAssertEqual(board.data(forType: .png), try c.result().png)
      let copies = board.changeCount
      original.setFrameOrigin(CGPoint(x: 200, y: 100))
      let moved = original.frame
      c.zoomTo(1.25)
      let zoom = try XCTUnwrap(c.enclosingScrollView?.magnification)
      c.controls.action?(.scroll)
      let initial = try XCTUnwrap(app.scrolling)
      XCTAssertEqual(initial.source.area, crop)
      XCTAssertEqual(initial.shade.frame, screen.frame)
      XCTAssertTrue(initial.shade.ignoresMouseEvents)
      XCTAssertFalse(initial.shade.canBecomeKey)
      XCTAssertFalse(initial.shade.canBecomeMain)
      let shade = try XCTUnwrap(initial.shade.contentView as? CaptureShade)
      XCTAssertEqual(shade.opening, crop)
      XCTAssertEqual(initial.shade.convertToScreen(shade.convert(crop, to: nil)), source.frame)
      try await waitUntil { initial.status.ready }
      XCTAssertEqual(reads, 0)
      initial.end(false)
      XCTAssertNil(app.scrolling)
      XCTAssertTrue(app.editor === original)
      XCTAssertEqual(shown, [ObjectIdentifier(original), ObjectIdentifier(original)])
      XCTAssertEqual(original.frame, moved)
      XCTAssertEqual(c.enclosingScrollView?.magnification, zoom)
      XCTAssertEqual(board.changeCount, copies)

      c.commit(Mark(tool: .mask, points: [.zero, CGPoint(x: 42, y: 28)], width: 2, color: .red))
      XCTAssertTrue(c.controls.hasMarks)
      XCTAssertFalse(c.canStartScroll)
      app.begin(.scroll, fromShortcut: true)
      XCTAssertNil(app.scrolling)
      XCTAssertTrue(app.editor === original)
      XCTAssertEqual(c.marks.count, 1)
      XCTAssertEqual(board.changeCount, copies)
      c.history(false)
      XCTAssertTrue(c.canStartScroll)
      XCTAssertFalse(c.controls.hasMarks)
      app.begin(.scroll, fromShortcut: true)
      let second = try XCTUnwrap(app.scrolling)
      try await waitUntil { second.status.summary.contains("280 px") }
      second.handle(.enter)
      try await waitUntil { app.scrolling == nil }
      let joined = try canvas(app)
      XCTAssertFalse(joined === c)
      XCTAssertFalse(joined.controls.scroll)
      XCTAssertNil(app.quick)
      XCTAssertEqual(joined.source.width, 224)
      XCTAssertEqual(joined.source.height, 280)
      let expected = try SafeImage(
        source: image, crop: CGRect(x: 40, y: 46, width: 224, height: 280),
        scale: 1, marks: [])
      XCTAssertEqual(try joined.result().png, expected.png)
      XCTAssertEqual(board.data(forType: .png), expected.png)
      c.controls.action?(.scroll)
      XCTAssertNil(app.scrolling)
      joined.controls.action?(.copy)
      XCTAssertNil(app.editor)
      XCTAssertNotNil(app.quick)
    }

    func testFloatingPreferencesProtectPrivateShotsAndExcludeIneligibleImages() async throws {
      _ = NSApplication.shared
      let screen = try XCTUnwrap(NSScreen.main)
      let app = SafeShotApp()
      let board = NSPasteboard.withUniqueName()
      app.reviewClipboard = board
      app.presentShot = { panel, _ in XCTAssertFalse(panel.isVisible) }
      let suite = "studio.safeshot.floating." + UUID().uuidString
      let prefs = try XCTUnwrap(UserDefaults(suiteName: suite))
      defer {
        app.closeCapture()
        app.clearQuick()
        board.releaseGlobally()
        prefs.removePersistentDomain(forName: suite)
      }
      let image = try Raster(160, 99).image()
      let source = ScrollSource(
        screen: screen, area: CGRect(x: 100, y: 150, width: 160, height: 99)
      ) {
        XCTFail("Small screenshots cannot start a scroll capture")
        return image
      }
      prefs.set(false, forKey: "floatCapture")
      app.completeCapture(image, on: screen, source: source, delivery: CaptureDelivery(prefs))
      XCTAssertNotNil(app.quick)
      XCTAssertNil(app.editor)
      app.clearQuick()
      prefs.set(false, forKey: "autoCopy")
      prefs.set(false, forKey: "preview")
      let count = board.changeCount
      app.completeCapture(image, on: screen, source: source, delivery: CaptureDelivery(prefs))
      XCTAssertFalse(try canvas(app).controls.scroll)
      XCTAssertNil(app.quick)
      XCTAssertEqual(board.changeCount, count)
      app.editor?.escape?()
      XCTAssertNil(app.editor)
      app.edit(try Raster(300, 260).image(), on: screen)
      XCTAssertFalse(try canvas(app).controls.scroll)
      XCTAssertEqual(board.changeCount, count)
    }

    func testFloatAnchorsImageAndClampsBothToolbarsToOffsetScreen() async {
      let screen = CGRect(x: -1440, y: -290, width: 1440, height: 900)
      let center = CGRect(x: -990, y: 65, width: 310, height: 260)
      for box in [
        center, CGRect(x: -1440, y: 520, width: 200, height: 90),
        CGRect(x: -300, y: -290, width: 300, height: 600), screen,
      ] {
        let layout = EditorLayout(image: box.size, available: screen, displayScale: 2, anchor: box)
        XCTAssertTrue(screen.contains(layout.panel))
        if box == center {
          XCTAssertEqual(
            layout.viewport.offsetBy(dx: layout.panel.minX, dy: layout.panel.minY), box)
        }
      }
    }
  }
#endif
