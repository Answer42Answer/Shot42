#if DEBUG
  import AppKit
  import ScreenCaptureKit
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
