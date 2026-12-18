import AppKit
import CoreVideo
import XCTest

@testable import SafeShot

@MainActor final class WindowMotionTests: XCTestCase {
  private let size = CGSize(width: 1920, height: 1080)
  private func box(at origin: CGPoint) -> CGRect {
    CGRect(
      x: origin.x / size.width, y: origin.y / size.height, width: 248 / size.width,
      height: 54 / size.height)
  }

  // Draw a light window with a text label on a darker background, entirely in memory.
  private func frame(_ origins: [CGPoint]) throws -> CVPixelBuffer {
    var buffer: CVPixelBuffer?
    let width = Int(size.width)
    let height = Int(size.height)
    XCTAssertEqual(
      CVPixelBufferCreate(
        nil, width, height, kCVPixelFormatType_32BGRA,
        [kCVPixelBufferIOSurfacePropertiesKey as String: [:]] as CFDictionary, &buffer),
      kCVReturnSuccess)
    let b = try XCTUnwrap(buffer)
    CVPixelBufferLockBaseAddress(b, [])
    defer { CVPixelBufferUnlockBaseAddress(b, []) }
    let context = try XCTUnwrap(
      CGContext(
        data: CVPixelBufferGetBaseAddress(b), width: width, height: height,
        bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(b),
        space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue
          | CGImageAlphaInfo.premultipliedFirst.rawValue))
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
    context.setFillColor(gray: 0.27, alpha: 1)
    context.fill(CGRect(origin: .zero, size: size))
    for p in origins {
      let y = size.height - p.y - 54
      context.setFillColor(gray: 0.96, alpha: 1)
      context.fill(CGRect(x: p.x - 48, y: y - 310, width: 570, height: 440))
      ("Mock user 84729" as NSString).draw(
        at: CGPoint(x: p.x + 12, y: y + 11),
        withAttributes: [
          .font: NSFont.systemFont(ofSize: 25, weight: .medium), .foregroundColor: NSColor.black,
        ])
    }
    context.flush()
    return b
  }
  func testEditTrackerRequiresAgreementDuringOcclusionAndAfterCuts() async throws {
    _ = NSApplication.shared
    let start = CGPoint(x: 125, y: 230)
    let end = CGPoint(x: 980, y: 128)
    let ci = CIImage(cvPixelBuffer: try frame([start]))
    let image = try XCTUnwrap(CIContext().createCGImage(ci, from: ci.extent))
    let tracker = try EditTracker(box: box(at: start), image: image)
    XCTAssertNil(try tracker.next(frame([start, end]), afterCut: true))
    XCTAssertNil(try tracker.next(frame([]), afterCut: false))
    let occluded = try frame([end])
    CVPixelBufferLockBaseAddress(occluded, [])
    let bytes = CVPixelBufferGetBaseAddress(occluded)!
    let stride = CVPixelBufferGetBytesPerRow(occluded)
    // A floating control obscures the middle of the label after a jump.
    for y in Int(end.y)..<Int(end.y + 54) {
      memset(bytes + y * stride + Int(end.x + 88) * 4, 0x40, 68 * 4)
    }
    CVPixelBufferUnlockBaseAddress(occluded, [])
    let found = try XCTUnwrap(tracker.next(occluded, afterCut: false))
    XCTAssertTrue(found.contains(box(at: end)))
    XCTAssertLessThan(found.width, box(at: end).width * 1.5)
    XCTAssertTrue(try XCTUnwrap(tracker.next(frame([end]), afterCut: false)).contains(box(at: end)))
  }

  func testMovingWindowTextAndAmbiguousRecovery() async throws {
    _ = NSApplication.shared
    let start = CGPoint(x: 125, y: 230)
    let ci = CIImage(cvPixelBuffer: try frame([start]))
    let image = try XCTUnwrap(CIContext().createCGImage(ci, from: ci.extent))
    let tracker = try FilmTracker(box: box(at: start), referenceImage: image)
    for p in [
      start, CGPoint(x: 167, y: 287), CGPoint(x: 227, y: 315),
      CGPoint(x: 1149, y: 746), CGPoint(x: 1198, y: 688),
    ] {
      let input = try frame([p])
      let time = hostSeconds()
      let mask = try XCTUnwrap(tracker.next(input))
      print("TEXT movement at \(p) in \((hostSeconds() - time)*1000) ms")
      XCTAssertTrue(mask.contains(box(at: p)))
      XCTAssertLessThan(mask.width, box(at: p).width * 1.5)
    }
    XCTAssertNil(try tracker.next(frame([])))
    let end = CGPoint(x: 980, y: 128)
    XCTAssertNil(try tracker.next(frame([start, end])))
    XCTAssertTrue(try XCTUnwrap(tracker.next(frame([end]))).contains(box(at: end)))
  }
}
