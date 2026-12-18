import AppKit
import XCTest

@testable import SafeShot

@MainActor final class WindowPickerTests: XCTestCase {
  func testHighlightedInteriorIsNotClickThrough() async throws {
    _ = NSApplication.shared
    let picker = WindowPicker(frame: CGRect(x: 0, y: 0, width: 720, height: 480))
    picker.windows = [.init(id: 11, rect: picker.bounds.insetBy(dx: 32, dy: 32), name: "Test")]
    picker.active = 11
    let bitmap = try XCTUnwrap(
      NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: 720, pixelsHigh: 480, bitsPerSample: 8, samplesPerPixel: 4,
        hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
      ))
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    NSGraphicsContext.current = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: bitmap))
    picker.draw(picker.bounds)
    let inside = try XCTUnwrap(bitmap.colorAt(x: 96, y: 96)).alphaComponent
    let outside = try XCTUnwrap(bitmap.colorAt(x: 10, y: 10)).alphaComponent
    XCTAssertGreaterThan(inside, 0.01)
    XCTAssertLessThan(inside, 0.08)
    XCTAssertGreaterThan(outside, 0.35)
  }
}
