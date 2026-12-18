import AppKit
import XCTest

@testable import SafeShot

@MainActor final class RecordingShadeTests: XCTestCase {
  private let screen = CGRect(x: 0, y: 0, width: 800, height: 600)
  private let left = CGRect(x: -640, y: -200, width: 640, height: 480)

  private func hiddenShade() -> RecordingShade {
    _ = NSApplication.shared
    let displays = [screen, left]
    return RecordingShade(screens: { displays }) { panel in
      XCTAssertFalse(panel.isVisible)
      XCTAssertTrue(panel.ignoresMouseEvents)
      XCTAssertFalse(panel.canBecomeKey)
      XCTAssertFalse(panel.canBecomeMain)
      XCTAssertLessThan(panel.level.rawValue, NSWindow.Level.statusBar.rawValue)
    }
  }

  private func waitForFrame(_ frame: CGRect?, in shade: RecordingShade) async throws {
    let deadline = Date().addingTimeInterval(2)
    while shade.frame != frame, Date() < deadline {
      try await Task.sleep(for: .milliseconds(10))
    }
    XCTAssertEqual(shade.frame, frame)
  }

  func testRegionKeepsItsPanelAndFullScreenNeedsNoShade() async throws {
    let shade = hiddenShade()
    defer { shade.stop() }
    let area = CGRect(x: -610, y: -150, width: 300, height: 210)
    shade.show(area)
    XCTAssertEqual(shade.panels.count, 1)
    let panel = try XCTUnwrap(shade.panels.first)
    XCTAssertEqual(panel.frame, left)
    let view = try XCTUnwrap(panel.contentView as? CaptureShade)
    XCTAssertEqual(view.opening, CGRect(x: 30, y: 220, width: 300, height: 210))
    XCTAssertEqual(panel.convertToScreen(view.convert(view.opening, to: nil)), area)
    // Reapplying the selection during setup, countdown or cancellation must not flash.
    shade.show(area)
    XCTAssertTrue(panel === shade.panels.first)
    shade.show(screen)
    XCTAssertTrue(shade.panels.isEmpty)
    XCTAssertFalse(panel.isVisible)
    shade.show(area)
    shade.stop()
    XCTAssertTrue(shade.panels.isEmpty)
    XCTAssertNil(shade.frame)
  }

  func testWindowFollowsResizeAndCrossesDisplaysWithoutASeam() async throws {
    let shade = hiddenShade()
    defer { shade.stop() }
    let original = CGRect(x: 100, y: 80, width: 500, height: 320)
    var current: CGRect? = original
    shade.show(original) { current }
    let first = try XCTUnwrap(shade.panels.first)
    let view = try XCTUnwrap(first.contentView as? CaptureShade)
    let moved = CGRect(x: -180, y: 50, width: 420, height: 200)
    current = moved
    try await waitForFrame(moved, in: shade)
    XCTAssertEqual(shade.panels.count, 2)
    XCTAssertTrue(first === shade.panels.first)
    XCTAssertEqual(view.opening, CGRect(x: -180, y: 350, width: 420, height: 200))
    for panel in shade.panels {
      let opening = try XCTUnwrap(panel.contentView as? CaptureShade)
      XCTAssertEqual(panel.convertToScreen(opening.convert(opening.opening, to: nil)), moved)
      let bitmap = try XCTUnwrap(opening.bitmapImageRepForCachingDisplay(in: opening.bounds))
      opening.cacheDisplay(in: opening.bounds, to: bitmap)
      let image = try Raster(XCTUnwrap(bitmap.cgImage))
      func alpha(_ x: CGFloat, _ y: CGFloat) -> UInt8 {
        let col = Int((x - panel.frame.minX) * CGFloat(image.w) / panel.frame.width)
        let row = Int((panel.frame.maxY - y) * CGFloat(image.h) / panel.frame.height)
        return image.bytes[4 * (row * image.w + col) + 3]
      }
      // Both sides of the seam must be clear right up to the display boundary.
      let inside = panel.frame == screen ? 0.1 : -0.1
      XCTAssertEqual(alpha(inside, 160), 0)
      XCTAssertEqual(Int(alpha(inside, 25)), 115, accuracy: 1)
      if panel.frame == screen {
        // The old position must no longer be bright.
        XCTAssertEqual(Int(alpha(400, 300)), 115, accuracy: 1)
      }
    }
    current = nil
    try await waitForFrame(nil, in: shade)
    XCTAssertTrue(shade.panels.isEmpty)
    current = original
    try await waitForFrame(original, in: shade)
    XCTAssertEqual(shade.panels.count, 1)
    shade.stop()
    try await Task.sleep(for: .milliseconds(90))
    XCTAssertTrue(shade.panels.isEmpty)
    XCTAssertNil(shade.frame)
  }

  func testMaskPosterStaysFixedUntilReturningToLiveWindow() async throws {
    let shade = hiddenShade()
    defer { shade.stop() }
    let poster = CGRect(x: 0, y: 70, width: 320, height: 400)
    var live = CGRect(x: 120, y: 70, width: 320, height: 400)
    shade.show(poster) { live }
    XCTAssertEqual(shade.frame, live)
    shade.show(poster)
    live.origin.x = 440
    try await Task.sleep(for: .milliseconds(100))
    XCTAssertEqual(shade.frame, poster)
    shade.show(poster) { live }
    XCTAssertEqual(shade.frame, live)
  }
}
