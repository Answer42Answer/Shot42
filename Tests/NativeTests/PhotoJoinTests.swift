import AppKit
import XCTest

@testable import SafeShot

final class PhotoJoinTests: XCTestCase {
  private func tile(_ w: Int, _ h: Int, _ value: UInt8) throws -> CGImage {
    let r = try Raster(w, h)
    for i in 0..<(w * h) {
      r.bytes[i * 4] = value
      r.bytes[i * 4 + 1] = 0
      r.bytes[i * 4 + 2] = 0
      r.bytes[i * 4 + 3] = 255
    }
    return try r.image()
  }

  func testTwoAxesPreserveOrderAndAspect() throws {
    let a = try tile(220, 110, 130)
    let b = try tile(110, 220, 43)
    let v = try Raster(PhotoJoin([a, b], mode: .vertical).render())
    XCTAssertEqual([v.w, v.h], [220, 550])
    XCTAssertEqual(v.bytes[0], 130)
    XCTAssertEqual(v.bytes[110 * v.w * 4], 43)
    let h = try Raster(PhotoJoin([b, a], mode: .horizontal).render())
    XCTAssertEqual([h.w, h.h], [550, 220])
    XCTAssertEqual(h.bytes[109 * 4], 43)
    XCTAssertEqual(h.bytes[110 * 4], 130)
    let scaled = try PhotoJoin([b, a], mode: .horizontal).render(maxPixels: 4000)
    XCTAssertLessThanOrEqual(scaled.width * scaled.height, 4000)
  }

  func testPinnedBarsAndIndependentRepair() throws {
    func page(_ offset: Int) throws -> CGImage {
      let r = try Raster(330, 620)
      for y in 0..<620 {
        for x in 0..<330 {
          let i = (y * 330 + x) * 4
          let yy = (y < 90 || y >= 550) ? 0 : y + offset
          r.bytes[i] = UInt8(truncatingIfNeeded: yy * 239 + x)
          r.bytes[i + 1] = UInt8(truncatingIfNeeded: yy * yy + 83 * x)
          r.bytes[i + 2] = UInt8(truncatingIfNeeded: (x + yy) * yy / 7)
          r.bytes[i + 3] = 255
        }
      }
      return try r.image()
    }
    let a = try page(0)
    let b = try page(137)
    let c = try tile(330, 620, 100)
    var plan = try PhotoJoin([a, b, c], mode: .scroll)
    let first = plan.seams[0]
    XCTAssertTrue(first.verified)
    XCTAssertFalse(plan.seams[1].verified)
    XCTAssertEqual(try plan.render().height, 1377)
    plan.seams[1] = JoinSeam(tail: 56, head: 121, verified: true)
    XCTAssertEqual(try plan.render().height, 1200)
    XCTAssertEqual(plan.seams[0], first)
    plan.seams[1].tail = 620
    XCTAssertThrowsError(try plan.render())
    XCTAssertThrowsError(try PhotoJoin([], mode: .scroll))
  }

  func testStampAppliesOnceAndCannotRestoreRedactedPixels() throws {
    let source = try tile(420, 600, 195)
    var stamp = Watermark()
    let crop = CGRect(x: 0, y: 0, width: 420, height: 600)
    XCTAssertTrue(try stamp.apply(source) === source)
    stamp.enabled = true
    let mark = Mark(
      tool: .mask, points: [CGPoint(x: 20, y: 30), CGPoint(x: 235, y: 310)], width: 3, color: .red)
    let output = try SafeImage(
      source: source, crop: crop, scale: 1, marks: [mark], watermark: stamp)
    let layers = try XCTUnwrap(output.stampLayers)
    let base = try Raster.render(source, crop: crop, scale: 1, marks: [mark])
    XCTAssertEqual(try Raster.png(base), try Raster.png(layers.image))
    XCTAssertNotEqual(try Raster.png(source), try Raster.png(layers.image))
    XCTAssertTrue(layers.marks.isEmpty)
    let second = try SafeImage(
      source: layers.image, crop: crop, scale: 1, marks: [], watermark: stamp)
    XCTAssertEqual(second.png, output.png)
    stamp.tiled = true
    XCTAssertNotEqual(try Raster.png(stamp.apply(base)), output.png)
    stamp.usesLogo = true
    XCTAssertThrowsError(try stamp.apply(base))
  }

  func testLogoPositionAndPNGDecoding() throws {
    let source = try tile(800, 600, 0)
    var stamp = Watermark()
    stamp.enabled = true
    stamp.usesLogo = true
    stamp.opacity = 1
    stamp.logo = try Raster.png(tile(100, 50, 215))
    let pixels = try Raster(stamp.apply(source))
    XCTAssertEqual(pixels.bytes[(550 * 800 + 740) * 4], 215)
    XCTAssertEqual(pixels.bytes[(50 * 800 + 50) * 4], 0)
    let decoded = try PhotoDecoder.image(Raster.png(source), maxPixels: 120_000)
    XCTAssertEqual([decoded.width, decoded.height], [400, 300])
    XCTAssertThrowsError(try PhotoDecoder.image(Data()))
  }

  @MainActor func testLanguageSwitchKeepsStoredChoiceIdentifiers() throws {
    let defaults = UserDefaults.standard
    let value = defaults.object(forKey: Language.key)
    defer { defaults.set(value, forKey: Language.key) }
    defaults.set("en", forKey: Language.key)
    XCTAssertEqual(Action.recordArea.title, "Record Area")
    XCTAssertEqual(ShieldTool.follow.label, "Track mask")
    XCTAssertEqual(Mode.pixel.label, "Pixel")
    XCTAssertEqual(Tool.mask.title, "Redaction")
    XCTAssertEqual(ShotTheme.system.title, "System")
    XCTAssertEqual(JoinMode.horizontal.label, "Horizontal")
    let key = Action.area.pref
    defaults.set("zh-Hans", forKey: Language.key)
    XCTAssertEqual(ShieldTool.follow.label, "追踪打码")
    XCTAssertEqual(Tool.mask.title, "安全打码")
    XCTAssertEqual(Action.area.pref, key)
  }

  func testShuffledAndReversedScreensFindContentOrder() throws {
    let doc = try Raster(320, 1600)
    var state: UInt32 = 42
    for i in 0..<(doc.w * doc.h) {
      state = state &* 1_664_525 &+ 1_013_904_223
      doc.bytes[4 * i] = UInt8(truncatingIfNeeded: state >> 24)
      doc.bytes[4 * i + 1] = UInt8(truncatingIfNeeded: state >> 18)
      doc.bytes[4 * i + 2] = UInt8(truncatingIfNeeded: state >> 9)
      doc.bytes[4 * i + 3] = 255
    }
    let source = try doc.image()
    let pages = try [0, 215, 455, 810, 1040].map { y in
      try XCTUnwrap(source.cropping(to: CGRect(x: 0, y: y, width: 320, height: 560)))
    }
    for indexes in [[4, 3, 2, 1, 0], [3, 0, 4, 1, 2], [0, 1, 2, 3, 4]] {
      let p = try PhotoJoin(indexes.map { pages[$0] }, mode: .scroll)
      XCTAssertEqual(p.order.map { indexes[$0] }, Array(0...4))
      XCTAssertTrue(p.seams.allSatisfy(\.verified))
      let out = try Raster(p.render())
      XCTAssertEqual(out.h, 1600)
      if out.h == 1600 { XCTAssertEqual(memcmp(out.bytes, doc.bytes, 320 * 1600 * 4), 0) }
    }
  }

  func testManualPushAxesAndLimitsAreIndependent() throws {
    let photos = try [50, 100, 150].map { try tile(120, 190, UInt8($0)) }
    for mode in [JoinMode.vertical, .horizontal] {
      var p = try PhotoJoin(photos, mode: mode)
      XCTAssertEqual(p.order, [0, 1, 2])
      p.seams[0] = p.pushed(p.seams[0], at: 0, before: true, pixels: 38)
      p.seams[0] = p.pushed(p.seams[0], at: 0, before: false, pixels: -27)
      XCTAssertEqual(p.seams[0], JoinSeam(tail: 38, head: 27, verified: true))
      XCTAssertEqual(p.seams[1].head + p.seams[1].tail, 0)
      let out = try p.render()
      XCTAssertEqual(
        mode == .horizontal ? out.width : out.height, (mode == .horizontal ? 360 : 570) - 65)
      let other = p.pushed(p.seams[1], at: 1, before: true, pixels: 10000)
      XCTAssertEqual(other.tail, p.axisLength(1) - 28)
      let restored = p.pushed(p.seams[0], at: 0, before: false, pixels: 120)
      XCTAssertEqual(restored.head, 0)
      XCTAssertEqual(restored.tail, 38)
      p.reorder([2, 0, 1])
      XCTAssertEqual(p.seams[1], JoinSeam(tail: 38, head: 27, verified: true))
      XCTAssertEqual(p.seams[0], JoinSeam(verified: true))
    }
  }

  func testStrokeRedactsOnlyItsPathIncludingSingleTaps() throws {
    let size = CGRect(x: 0, y: 0, width: 320, height: 400)
    let image = try tile(320, 400, 1)
    let other = try Raster(image)
    for y in 40..<60 {
      for x in 72..<249 { other.bytes[4 * (320 * y + x)] = 255 }
    }
    let secret = try other.image()
    for mode in Mode.allCases {
      var mask = Mask()
      mask.mode = mode
      mask.step = 10
      mask.pad = 2
      let m = Mark(
        tool: .mask,
        points: [CGPoint(x: 60, y: 50), CGPoint(x: 265, y: 50), CGPoint(x: 265, y: 230)],
        width: 20, color: .red, mask: mask, brush: true)
      var dot = m
      dot.points = [CGPoint(x: 70, y: 340)]
      func render(_ source: CGImage) throws -> CGImage {
        try Raster.render(source, crop: size, scale: 1, marks: [m, dot])
      }
      let output = try render(image)
      XCTAssertEqual(try Raster.png(output), try Raster.png(render(secret)))
      let result = try Raster(output)
      func replaced(_ x: Int, _ y: Int) -> Bool {
        let p = result.bytes + 4 * (y * 320 + x)
        return p[1] != 0 && p[3] == 255
      }
      XCTAssertTrue(replaced(70, 340))
      XCTAssertTrue(replaced(265, 185))
      XCTAssertFalse(replaced(160, 150))
      XCTAssertFalse(replaced(70, 60 + 20))
      let clipped = try Raster(
        Raster.render(
          image, crop: CGRect(x: 20, y: 30, width: 260, height: 330), scale: 1, marks: [m, dot]))
      XCTAssertNotEqual(clipped.bytes[4 * (20 * 260 + 60) + 1], 0)
    }
  }

  func testFullWatermarkGridReachesEveryRegion() throws {
    let logo = try Raster.png(tile(160, 64, 255))
    for size in [(480, 480), (320, 1900), (1200, 300)] {
      let source = try tile(size.0, size.1, 0)
      for angle in [0.0, -30, 48, 90] {
        var w = Watermark()
        w.enabled = true
        w.tiled = true
        w.angle = angle
        w.fraction = 0.8
        w.spacing = 2
        w.usesLogo = true
        w.logo = logo
        let out = try Raster(w.apply(source))
        var regions = Set<Int>()
        for y in stride(from: 0, to: out.h, by: 2) {
          for x in stride(from: 0, to: out.w, by: 2) where out.bytes[4 * (y * out.w + x)] > 5 {
            regions.insert((y * 3 / out.h) * 3 + x * 3 / out.w)
          }
        }
        XCTAssertEqual(regions.count, 9, "\(size) · \(angle)")
      }
    }
  }
}
