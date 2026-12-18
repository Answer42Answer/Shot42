#if DEBUG
  import AppKit
  import ScreenCaptureKit
  import SwiftUI
  import XCTest
  @testable import SafeShot

  // Only run from a host with existing screen access. The filters explicitly
  // include just our own synthetic window. No desktop is written to disk.
  final class DisplayTests: XCTestCase {
    @MainActor func testLiveDisplayPipeline() async throws {
      guard ProcessInfo.processInfo.environment["SAFE_SHOT_LIVE_TEST"] == "1" else {
        throw XCTSkip("Opt in with SAFE_SHOT_LIVE_TEST=1")
      }
      guard CGPreflightScreenCaptureAccess() else {
        throw XCTSkip("No pre-existing host permission")
      }
      _ = NSApplication.shared
      XCTAssertFalse(NSScreen.screens.isEmpty)
      for screen in NSScreen.screens {
        let box = CGRect(
          x: screen.frame.minX + 110, y: screen.frame.maxY - 510, width: 640, height: 410)
        let window = NSWindow(
          contentRect: box, styleMask: .borderless, backing: .buffered, defer: false, screen: screen
        )
        window.setFrame(box, display: false)
        window.isReleasedWhenClosed = false
        window.hasShadow = false
        window.backgroundColor = .white
        let view = NSImageView(frame: CGRect(origin: .zero, size: box.size))
        window.contentView = view
        view.imageScaling = .scaleAxesIndependently
        let page = try Raster(1280, 1800)
        var rng: UInt32 = 119
        for y in 0..<1800 {
          rng = rng &* 1_664_525 &+ 1_013_904_223
          let color = UInt8(rng >> 24)
          memset(page.bytes + y * 1280 * 4, Int32(color), 1280 * 4)
          for x in 0..<1280 { page.bytes[(y * 1280 + x) * 4 + 3] = 255 }
        }
        let source = try page.image()
        func show(_ y: Int) async throws {
          view.image = NSImage(
            cgImage: try XCTUnwrap(
              source.cropping(to: CGRect(x: 0, y: y, width: 1280, height: 820))), size: box.size)
          window.orderFrontRegardless()
          window.displayIfNeeded()
          try await Task.sleep(for: .milliseconds(220))
        }
        defer { window.orderOut(nil) }
        try await show(0)
        let content = try await SCShareableContent.excludingDesktopWindows(
          true, onScreenWindowsOnly: true)
        let target = try XCTUnwrap(
          content.windows.first {
            Int($0.windowID) == window.windowNumber
              && $0.owningApplication?.processID == ProcessInfo.processInfo.processIdentifier
          })
        let id = try XCTUnwrap(
          (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?
            .uint32Value)
        let display = try XCTUnwrap(content.displays.first { $0.displayID == id })
        let d = DisplayShot(screen: screen, display: display, only: target)
        let full = try await d.take()
        XCTAssertEqual(full.width, Int(screen.frame.width * d.scale))
        let rect = CGRect(x: 110, y: 100, width: 640, height: 410)
        let first = try await d.take(region: rect)
        let image = try Raster(first)
        XCTAssertEqual(image.w, Int(640 * d.scale))
        XCTAssertEqual(image.h, Int(410 * d.scale))
        let f = SCContentFilter(desktopIndependentWindow: target)
        let windowInfo =
          CGWindowListCopyWindowInfo([.optionIncludingWindow], target.windowID) as? [[String: Any]]
        let boundsInfo = windowInfo?.first?[kCGWindowBounds as String] as? [String: Any]
        print(
          "LIVE NS \(window.frame) SC \(target.frame) CG \(String(describing: boundsInfo)) filter \(f.contentRect) density \(f.pointPixelScale)"
        )
        let config = SCStreamConfiguration()
        config.width = image.w
        config.height = image.h
        config.showsCursor = false
        config.ignoreShadowsSingleWindow = true
        let one = try await SCScreenshotManager.captureImage(
          contentFilter: f, configuration: config)
        XCTAssertEqual(one.width, image.w)
        let sample = try Raster(one)
        let whole = try Raster(full)
        let locations = (0..<whole.h - 172).filter { y in
          [30, 110, 172].allSatisfy { i in
            whole.bytes[((i + y) * whole.w + 320) * 4] == image.bytes[(image.w * i + 100) * 4]
          }
        }
        print(
          "LIVE origin candidates \(locations) display \(display.frame) content \(d.filter.contentRect) target \(target.frame)"
        )
        for y in [30, 110, 172] {
          let index = (image.w * y + 100) * 4
          let global =
            ((y + Int(rect.minY * d.scale)) * whole.w + 100 + Int(rect.minX * d.scale)) * 4
          XCTAssertEqual(image.bytes[index], sample.bytes[index], accuracy: 2)
          XCTAssertEqual(image.bytes[index], whole.bytes[global], accuracy: 2)
        }
        // Use the same region canvas, target mapping and window-only capture
        // path as the live shortcut. Allow only the synthetic test window.
        let app = SafeShotApp()
        app.presentShot = { panel, _ in XCTAssertFalse(panel.isVisible) }
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        app.reviewClipboard = pasteboard
        let before = pasteboard.changeCount
        let panel = ShotPanel(screen.frame)
        let canvas = CanvasView(full, scale: d.scale)
        panel.contentView = canvas
        app.panels = [panel]
        defer { app.closeCapture() }
        app.enableWindowPicking(
          on: canvas, panel: panel, screen: screen, windows: CaptureWindow.ordered([target]),
          display: d)
        let candidate = try XCTUnwrap(canvas.windowTargets.first)
        XCTAssertEqual(candidate.rect, rect)
        let position = CGPoint(x: rect.midX, y: rect.midY)
        func click(_ type: NSEvent.EventType, dx: CGFloat = 0, dy: CGFloat = 0) throws {
          let point = CGPoint(x: position.x + dx, y: position.y + dy)
          let event = try XCTUnwrap(
            NSEvent.mouseEvent(
              with: type, location: canvas.convert(point, to: nil), modifierFlags: [], timestamp: 0,
              windowNumber: panel.windowNumber, context: nil, eventNumber: 1, clickCount: 1,
              pressure: 1))
          switch type {
          case .leftMouseDown: canvas.mouseDown(with: event)
          case .leftMouseUp: canvas.mouseUp(with: event)
          case .mouseMoved: canvas.mouseMoved(with: event)
          default: XCTFail("unhandled event")
          }
        }
        try click(.mouseMoved)
        XCTAssertEqual(canvas.hoverTarget?.id, target.windowID)
        try click(.leftMouseDown)
        try click(.leftMouseUp, dx: 135, dy: 78)
        XCTAssertEqual(canvas.crop.size, CGSize(width: 135, height: 78))
        XCTAssertEqual(try canvas.result().image.width, Int(135 * d.scale))
        XCTAssertNil(app.editor)
        canvas.crop = .zero
        try click(.mouseMoved)
        try click(.leftMouseDown)
        try click(.leftMouseUp)
        let waitUntil = Date().addingTimeInterval(4)
        while app.busy && Date() < waitUntil { try await Task.sleep(for: .milliseconds(30)) }
        XCTAssertNil(app.quick)
        XCTAssertNil(app.editor)
        let editor = try XCTUnwrap(app.panels.first?.contentView as? CanvasView)
        XCTAssertEqual(editor.crop, rect)
        XCTAssertTrue(editor.controls.scroll)
        let captured = try editor.result()
        XCTAssertEqual(editor.window?.screen, screen)
        XCTAssertEqual(pasteboard.changeCount, before)
        editor.controls.action?(.copy)
        app.clearQuick()
        XCTAssertEqual(pasteboard.data(forType: .png), captured.png)
        XCTAssertEqual(captured.image.width, one.width)
        XCTAssertEqual(captured.image.height, one.height)
        let actual = try Raster(captured.image)
        if actual.w == sample.w && actual.h == sample.h {
          XCTAssertEqual(memcmp(actual.bytes, sample.bytes, sample.w * sample.h * 4), 0)
        }
        app.closeCapture()
        print(
          "LIVE hover + click window \(one.width)x\(one.height), free drag \(Int(135 * d.scale))x\(Int(78 * d.scale))"
        )
        let s = try Stitcher(first)
        try await show(200)
        let next = try await d.take(region: rect)
        XCTAssertEqual(try s.add(next), Int(d.scale * 100))
        let merged = try s.finish()
        XCTAssertEqual(merged.height, Int(d.scale * 510))
        print(
          "LIVE display \(screen.frame) @\(d.scale)x full \(full.width)x\(full.height), region \(image.w)x\(image.h), window \(one.width)x\(one.height), stitched \(merged.height)"
        )
      }
    }
  }
#endif
