import AppKit
import ImageIO
import XCTest

@testable import SafeShot

final class SafeShotTests: XCTestCase {
  func testPNGDoesNotDependOnHiddenPixels() throws {
    let crop = CGRect(x: 2, y: 3, width: 45, height: 35)
    let rect = CGRect(x: 12, y: 11, width: 24, height: 14)
    for style in Mode.allCases {
      let mask = Mask(mode: style, step: 9, pad: 0, light: false, seed: 239)
      let mark = Mark(
        tool: .mask, points: [CGPoint(x: 6.4, y: 5.8), CGPoint(x: 17.9, y: 12.3)], width: 3,
        color: .black, mask: mask)
      var prior: Data?
      for i in 0..<16 {
        let r = try Raster(100, 90)
        memset(r.bytes, 255, r.w * r.h * 4)
        try r.cover(rect, Mask(mode: .noise, step: 5, pad: 0, light: i % 2 == 0, seed: UInt32(i)))
        let image = try Raster.render(r.image(), crop: crop, scale: 2, marks: [mark])
        let png = try Raster.png(image)
        if let prior = prior { XCTAssertEqual(prior, png) }
        prior = png
        let src = try XCTUnwrap(CGImageSourceCreateWithData(png as CFData, nil))
        XCTAssertEqual(CGImageSourceGetCount(src), 1)
        let decoded = try Raster(XCTUnwrap(CGImageSourceCreateImageAtIndex(src, 0, nil)))
        XCTAssertEqual(decoded.w, 90)
        XCTAssertEqual(decoded.h, 70)
        XCTAssertEqual(decoded.bytes[(5 * 90 + 8) * 4 + 3], 255)
        XCTAssertLessThan(decoded.bytes[(5 * 90 + 8) * 4], 240)
        XCTAssertEqual(decoded.bytes[(4 * 90 + 8) * 4], 255)
      }
    }
  }
  func testClipAtEdge() throws {
    let m = Mask(mode: .solid, step: 8, pad: 4, light: true, seed: 1)
    let crop = CGRect(x: 4, y: 2, width: 10, height: 10)
    XCTAssertEqual(m.bounds(CGRect(x: 1, y: 1, width: 7, height: 7), scale: 2, crop: crop), crop)
    let r = try Raster(10, 10)
    XCTAssertThrowsError(try r.cover(crop, m))
  }
  func testSeams() throws {
    let page = try Raster(128, 512)
    var state: UInt32 = 777
    for i in 0..<(page.w * page.h) {
      state = state &* 1_664_525 &+ 1_013_904_223
      for channel in 0..<3 { page.bytes[i * 4 + channel] = UInt8(state >> 24) }
      page.bytes[i * 4 + 3] = 255
    }
    let full = try page.image()
    func at(_ y: Int) throws -> CGImage {
      try XCTUnwrap(full.cropping(to: CGRect(x: 0, y: y, width: 128, height: 200)))
    }
    let stitch = try Stitcher(at(0))
    for pair in [(50, 50), (170, 120), (170, 0), (192, 22), (312, 120)] {
      XCTAssertEqual(try stitch.add(at(pair.0)), pair.1)
    }
    let merged = try Raster(stitch.finish())
    XCTAssertEqual(merged.h, 512)
    XCTAssertEqual(memcmp(page.bytes, merged.bytes, 128 * 512 * 4), 0)
  }
}
