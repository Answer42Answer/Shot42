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

  private func jpegRoundTrip(_ image: CGImage, quality: CGFloat = 0.82) throws -> CGImage {
    let rep = NSBitmapImageRep(cgImage: image)
    let data = try XCTUnwrap(rep.representation(using: .jpeg, properties: [.compressionFactor: quality]))
    return try PhotoDecoder.image(data, maxSide: 4096, maxPixels: 16_000_000)
  }

  private func drawCardDocument(width: Int, cardHeight: Int, months: [String]) throws -> CGImage {
    let docH = months.count * cardHeight
    let r = try Raster(width, docH)
    let c = r.context
    c.setFillColor(red: 0.96, green: 0.97, blue: 0.98, alpha: 1)
    c.fill(CGRect(x: 0, y: 0, width: width, height: docH))
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: false)
    for (idx, month) in months.enumerated() {
      let top = CGFloat(docH - (idx + 1) * cardHeight)
      let card = CGRect(x: 16, y: top + 6, width: CGFloat(width - 32), height: CGFloat(cardHeight - 12))
      c.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
      c.fill(card)
      c.setStrokeColor(red: 0.86, green: 0.88, blue: 0.91, alpha: 1)
      c.setLineWidth(1)
      c.stroke(card)
      let headerAttrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.boldSystemFont(ofSize: 17),
        .foregroundColor: NSColor(red: 0.12, green: 0.15, blue: 0.20, alpha: 1),
      ]
      let labelAttrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 14),
        .foregroundColor: NSColor(red: 0.35, green: 0.38, blue: 0.44, alpha: 1),
      ]
      let numAttrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.monospacedDigitSystemFont(ofSize: 15, weight: .medium),
        .foregroundColor: NSColor(red: 0.08, green: 0.35, blue: 0.72, alpha: 1),
      ]
      ("工资薪金" as NSString).draw(at: CGPoint(x: 32, y: top + CGFloat(cardHeight) - 34), withAttributes: headerAttrs)
      (month as NSString).draw(at: CGPoint(x: CGFloat(width - 115), y: top + CGFloat(cardHeight) - 34), withAttributes: numAttrs)
      ("扣缴义务人：示例科技第\(idx + 1)分公司" as NSString).draw(at: CGPoint(x: 32, y: top + CGFloat(cardHeight) - 62), withAttributes: labelAttrs)
      ("收入：\(22000 + idx * 1375).\(String(format: "%02d", (idx * 37) % 100)) 元" as NSString).draw(at: CGPoint(x: 32, y: top + 34), withAttributes: labelAttrs)
      ("已申报税额：\(1480 + idx * 213).\(String(format: "%02d", (idx * 53) % 100)) 元" as NSString).draw(at: CGPoint(x: 32, y: 12 + top), withAttributes: numAttrs)
    }
    c.flush()
    return try r.image()
  }

  private func overlayFrame(
    doc: CGImage, offset: Int, height: Int, fixedTop: Int, fixedBottom: Int,
    clockMinute: String? = nil, scrollbarRatio: CGFloat? = nil, fabRect: CGRect? = nil
  ) throws -> CGImage {
    let w = doc.width
    let contentH = height - fixedTop - fixedBottom
    let r = try Raster(w, height)
    let c = r.context
    let slice = try XCTUnwrap(doc.cropping(to: CGRect(x: 0, y: offset, width: w, height: contentH)))
    c.draw(slice, in: CGRect(x: 0, y: fixedBottom, width: w, height: contentH))

    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: false)

    if fixedTop > 0 {
      let topY = CGFloat(height - fixedTop)
      c.setFillColor(red: 0.14, green: 0.42, blue: 0.85, alpha: 1)
      c.fill(CGRect(x: 0, y: topY, width: CGFloat(w), height: CGFloat(fixedTop)))
      if let clockMinute {
        (clockMinute as NSString).draw(
          at: CGPoint(x: 24, y: CGFloat(height - 28)),
          withAttributes: [.font: NSFont.boldSystemFont(ofSize: 15), .foregroundColor: NSColor.white])
      }
      ("收入纳税明细" as NSString).draw(
        at: CGPoint(x: 24, y: topY + CGFloat(fixedTop) - 72),
        withAttributes: [.font: NSFont.boldSystemFont(ofSize: 22), .foregroundColor: NSColor.white])
      ("年度累计收入合计" as NSString).draw(
        at: CGPoint(x: 24, y: topY + 64),
        withAttributes: [.font: NSFont.systemFont(ofSize: 15), .foregroundColor: NSColor(white: 0.92, alpha: 1)])
      ("¥ 284,312.80" as NSString).draw(
        at: CGPoint(x: 24, y: topY + 22),
        withAttributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 30, weight: .bold), .foregroundColor: NSColor.white])
      // Small summary pill inside the large fixed header.
      c.setFillColor(red: 0.10, green: 0.34, blue: 0.72, alpha: 1)
      c.fill(CGRect(x: CGFloat(w - 138), y: topY + 24, width: 114, height: 34))
      ("2026 年度" as NSString).draw(
        at: CGPoint(x: CGFloat(w - 122), y: topY + 32),
        withAttributes: [.font: NSFont.systemFont(ofSize: 14, weight: .semibold), .foregroundColor: NSColor.white])
    }

    if fixedBottom > 0 {
      c.setFillColor(red: 0.99, green: 0.99, blue: 1, alpha: 1)
      c.fill(CGRect(x: 0, y: 0, width: CGFloat(w), height: CGFloat(fixedBottom)))
      c.setFillColor(red: 0.85, green: 0.87, blue: 0.90, alpha: 1)
      c.fill(CGRect(x: 0, y: CGFloat(fixedBottom - 1), width: CGFloat(w), height: 1))
      ("批量申诉" as NSString).draw(
        at: CGPoint(x: 34, y: CGFloat(fixedBottom) / 2 - 8),
        withAttributes: [.font: NSFont.systemFont(ofSize: 14), .foregroundColor: NSColor.darkGray])
      ("导出明细" as NSString).draw(
        at: CGPoint(x: CGFloat(w - 102), y: CGFloat(fixedBottom) / 2 - 8),
        withAttributes: [.font: NSFont.systemFont(ofSize: 14), .foregroundColor: NSColor.darkGray])
    }

    if let scrollbarRatio {
      c.setFillColor(red: 0.4, green: 0.4, blue: 0.45, alpha: 0.65)
      let barH: CGFloat = 74
      let track = CGFloat(contentH) - barH - 16
      let by = CGFloat(fixedBottom) + 8 + track * (1 - scrollbarRatio)
      c.fill(CGRect(x: CGFloat(w - 8), y: by, width: 4, height: barH))
    }

    if let fabRect {
      // Top-down rect converted to CG bottom-left coordinates.
      let cgRect = CGRect(
        x: fabRect.minX, y: CGFloat(height) - fabRect.maxY, width: fabRect.width, height: fabRect.height)
      c.saveGState()
      c.setShadow(offset: CGSize(width: 0, height: -3), blur: 8, color: CGColor(gray: 0, alpha: 0.35))
      c.setFillColor(red: 0.93, green: 0.16, blue: 0.24, alpha: 1)
      c.fillEllipse(in: cgRect)
      c.restoreGState()
      c.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
      c.fill(CGRect(x: cgRect.midX - 10, y: cgRect.midY - 2, width: 20, height: 4))
      c.fill(CGRect(x: cgRect.midX - 2, y: cgRect.midY - 10, width: 4, height: 20))
    }

    c.flush()
    return try r.image()
  }

  func testTaxAppStyleLargeFixedHeaderChangingClockAndRepeatingCards() throws {
    let months = ["2026-08", "2026-07", "2026-06", "2026-05", "2026-04", "2026-03", "2026-02", "2026-01", "2025-12", "2025-11"]
    let doc = try drawCardDocument(width: 440, cardHeight: 120, months: months)
    let height = 960
    let fixedTop = 403     // 42% fixed header/summary card
    let fixedBottom = 86   // 9% fixed bottom bar
    let offsets = [0, 210, 420, 620]
    let clocks = ["12:01", "12:02", "12:03", "12:04"]
    let frames = try offsets.enumerated().map { idx, off in
      try overlayFrame(
        doc: doc, offset: off, height: height, fixedTop: fixedTop, fixedBottom: fixedBottom,
        clockMinute: clocks[idx])
    }

    // Forward order.
    let forward = try PhotoJoin(frames, mode: .scroll)
    XCTAssertEqual(forward.order, [0, 1, 2, 3])
    XCTAssertTrue(forward.seams.allSatisfy(\.verified))
    let expectedH = height + offsets.last!
    XCTAssertEqual(try forward.render().height, expectedH)
    for seam in forward.seams {
      XCTAssertGreaterThanOrEqual(seam.head, fixedTop)
      XCTAssertGreaterThanOrEqual(seam.tail, fixedBottom)
    }

    // Reversed order.
    let reversed = try PhotoJoin(frames.reversed(), mode: .scroll)
    XCTAssertEqual(reversed.order, [3, 2, 1, 0])
    XCTAssertTrue(reversed.seams.allSatisfy(\.verified))
    XCTAssertEqual(try reversed.render().height, expectedH)
  }

  func testFloatingButtonsAndScrollbarStitchCleanlyWithoutDuplication() throws {
    let months = (0..<12).map { String(format: "2026-%02d", 12 - $0) }
    let doc = try drawCardDocument(width: 420, cardHeight: 130, months: months)
    let height = 900
    let fixedTop = 100
    let fixedBottom = 60
    let offsets = [0, 240, 480]

    // Bottom-right floating action button with drop shadow + moving scrollbar.
    let bottomFab = CGRect(x: 342, y: 740, width: 52, height: 52)
    let bottomFrames = try offsets.enumerated().map { idx, off in
      try overlayFrame(
        doc: doc, offset: off, height: height, fixedTop: fixedTop, fixedBottom: fixedBottom,
        scrollbarRatio: CGFloat(idx) / 2.0, fabRect: bottomFab)
    }
    let bottomPlan = try PhotoJoin(bottomFrames, mode: .scroll)
    XCTAssertEqual(bottomPlan.order, [0, 1, 2])
    XCTAssertTrue(bottomPlan.seams.allSatisfy(\.verified))
    let bottomOut = try Raster(bottomPlan.render())
    XCTAssertEqual(bottomOut.h, height + offsets.last!)
    // Count distinct bright red FAB pixels inside the middle section where duplication would occur.
    var midRed = 0
    for y in 650..<1050 {
      for x in 340..<400 {
        let p = bottomOut.bytes + 4 * (y * bottomOut.w + x)
        if p[0] > 200 && p[1] < 80 && p[2] < 80 { midRed += 1 }
      }
    }
    XCTAssertEqual(midRed, 0, "Bottom-right floating button should not be duplicated in the middle")

    // Top-right floating button case.
    let topFab = CGRect(x: 342, y: 130, width: 52, height: 52)
    let topFrames = try offsets.enumerated().map { idx, off in
      try overlayFrame(
        doc: doc, offset: off, height: height, fixedTop: fixedTop, fixedBottom: fixedBottom,
        scrollbarRatio: CGFloat(idx) / 2.0, fabRect: topFab)
    }
    let topPlan = try PhotoJoin(topFrames, mode: .scroll)
    XCTAssertEqual(topPlan.order, [0, 1, 2])
    XCTAssertTrue(topPlan.seams.allSatisfy(\.verified))
    let topOut = try Raster(topPlan.render())
    XCTAssertEqual(topOut.h, height + offsets.last!)
    var midTopRed = 0
    for y in 260..<800 {
      for x in 340..<400 {
        let p = topOut.bytes + 4 * (y * topOut.w + x)
        if p[0] > 200 && p[1] < 80 && p[2] < 80 { midTopRed += 1 }
      }
    }
    XCTAssertEqual(midTopRed, 0, "Top-right floating button should not be duplicated in the middle")
  }

  func testLargeFixedHeaderWithSmallScrollPreventsSeamCollision() throws {
    let months = (0..<12).map { String(format: "2026-%02d", 12 - $0) }
    let doc = try drawCardDocument(width: 420, cardHeight: 110, months: months)
    let height = 960
    let fixedTop = 528     // 55% fixed top header
    let fixedBottom = 80
    let offsets = [0, 95, 190, 285]
    let frames = try offsets.map { off in
      try overlayFrame(
        doc: doc, offset: off, height: height, fixedTop: fixedTop, fixedBottom: fixedBottom)
    }
    let plan = try PhotoJoin(frames, mode: .scroll)
    XCTAssertEqual(plan.order, [0, 1, 2, 3])
    XCTAssertTrue(plan.seams.allSatisfy(\.verified))
    XCTAssertEqual(try plan.render().height, height + offsets.last!)
  }

  func testLossyCompressedAndDifferentHeightScreenshots() throws {
    let months = (0..<10).map { String(format: "2026-%02d", 10 - $0) }
    let doc = try drawCardDocument(width: 420, cardHeight: 120, months: months)
    let a = try jpegRoundTrip(
      overlayFrame(doc: doc, offset: 0, height: 900, fixedTop: 260, fixedBottom: 70), quality: 0.82)
    let b = try jpegRoundTrip(
      overlayFrame(doc: doc, offset: 220, height: 900, fixedTop: 260, fixedBottom: 70), quality: 0.82)
    let plan = try PhotoJoin([a, b], mode: .scroll)
    XCTAssertEqual(plan.order, [0, 1])
    XCTAssertTrue(plan.seams[0].verified)
    XCTAssertEqual(try plan.render().height, 1120)

    // Different heights (cropped screenshot pair from the same scrollable document).
    let tall = try XCTUnwrap(doc.cropping(to: CGRect(x: 0, y: 0, width: 420, height: 780)))
    let short = try XCTUnwrap(doc.cropping(to: CGRect(x: 0, y: 310, width: 420, height: 520)))
    let diffPlan = try PhotoJoin([tall, short], mode: .scroll)
    XCTAssertEqual(diffPlan.order, [0, 1])
    XCTAssertTrue(diffPlan.seams[0].verified)
    XCTAssertEqual(try diffPlan.render().height, 830)
  }

  func testPeriodicAndUnrelatedScreensRemainUnverified() throws {
    func stripes(shift: Int) throws -> CGImage {
      let r = try Raster(240, 480)
      for y in 0..<480 {
        let v = UInt8(((y + shift) % 16) * 15)
        for x in 0..<240 {
          let i = (y * 240 + x) * 4
          r.bytes[i] = v
          r.bytes[i + 1] = v
          r.bytes[i + 2] = v
          r.bytes[i + 3] = 255
        }
      }
      return try r.image()
    }
    let periodic = try PhotoJoin([stripes(shift: 0), stripes(shift: 5)], mode: .scroll)
    XCTAssertFalse(periodic.seams[0].verified)

    let a = try tile(240, 480, 30)
    let b = try tile(240, 480, 220)
    let unrelated = try PhotoJoin([a, b], mode: .scroll)
    XCTAssertFalse(unrelated.seams[0].verified)
  }

  func testIdenticalCompanyTaxCardsShuffledWithSmallOverlapAndExactCardStep() throws {
    let width = 440
    let cardHeight = 140
    let months = (0..<14).map { idx in
      let year = 2026 - (idx >= 8 ? 1 : 0)
      let month = idx >= 8 ? 20 - idx : 8 - idx
      return String(format: "%d-%02d", year, month)
    }
    let docH = months.count * cardHeight
    let docRaster = try Raster(width, docH)
    let dc = docRaster.context
    dc.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
    dc.fill(CGRect(x: 0, y: 0, width: width, height: docH))
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: dc, flipped: false)
    let titleAttrs: [NSAttributedString.Key: Any] = [
      .font: NSFont.boldSystemFont(ofSize: 16),
      .foregroundColor: NSColor(red: 0.16, green: 0.18, blue: 0.22, alpha: 1),
    ]
    let grayAttrs: [NSAttributedString.Key: Any] = [
      .font: NSFont.systemFont(ofSize: 14),
      .foregroundColor: NSColor(red: 0.53, green: 0.53, blue: 0.55, alpha: 1),
    ]
    let numAttrs: [NSAttributedString.Key: Any] = [
      .font: NSFont.monospacedDigitSystemFont(ofSize: 14, weight: .regular),
      .foregroundColor: NSColor(red: 0.53, green: 0.53, blue: 0.55, alpha: 1),
    ]
    for (idx, month) in months.enumerated() {
      let top = CGFloat(docH - (idx + 1) * cardHeight)
      dc.setFillColor(red: 0.92, green: 0.93, blue: 0.95, alpha: 1)
      dc.fill(CGRect(x: 16, y: top, width: CGFloat(width - 32), height: 1))
      ("工资薪金" as NSString).draw(at: CGPoint(x: 20, y: top + 108), withAttributes: titleAttrs)
      (month as NSString).draw(at: CGPoint(x: CGFloat(width - 96), y: top + 108), withAttributes: numAttrs)
      ("所得项目小类：正常工资薪金" as NSString).draw(at: CGPoint(x: 20, y: top + 82), withAttributes: grayAttrs)
      ("扣缴义务人：杭州阿里云飞天信息技术..." as NSString).draw(at: CGPoint(x: 20, y: top + 58), withAttributes: grayAttrs)
      let income = 64000 + idx * 7193
      let tax = 8200 + idx * 1427
      ("收入：\(income).\(String(format: "%02d", (idx * 37 + 19) % 100))元" as NSString).draw(
        at: CGPoint(x: 20, y: top + 34), withAttributes: numAttrs)
      ("已申报税额：\(tax).\(String(format: "%02d", (idx * 53 + 11) % 100))元" as NSString).draw(
        at: CGPoint(x: 20, y: top + 10), withAttributes: numAttrs)
    }
    dc.flush()
    NSGraphicsContext.restoreGraphicsState()
    let doc = try docRaster.image()

    let height = 960
    let fixedTop = 336     // 35% white header (status bar + nav bar + 4-row summary card)
    let fixedBottom = 29   // 3% home indicator
    let contentH = height - fixedTop - fixedBottom
    // Includes exact 1-card step (140), small ~165px overlap (430), and non-overlapping distant pairs.
    let offsets = [0, 140, 570, 810, 950, 1180]
    let clocks = ["00:18", "00:19", "00:20", "00:21", "00:22", "00:23"]
    let frames = try offsets.enumerated().map { idx, off -> CGImage in
      let r = try Raster(width, height)
      let c = r.context
      let slice = try XCTUnwrap(doc.cropping(to: CGRect(x: 0, y: off, width: width, height: contentH)))
      c.draw(slice, in: CGRect(x: 0, y: fixedBottom, width: width, height: contentH))

      NSGraphicsContext.saveGraphicsState()
      NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: false)
      let topY = CGFloat(height - fixedTop)
      c.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
      c.fill(CGRect(x: 0, y: topY, width: CGFloat(width), height: CGFloat(fixedTop)))
      // Status bar with changing clock.
      (clocks[idx] as NSString).draw(
        at: CGPoint(x: 28, y: CGFloat(height - 30)),
        withAttributes: [.font: NSFont.boldSystemFont(ofSize: 15), .foregroundColor: NSColor.black])
      // Nav bar.
      ("< 返回" as NSString).draw(
        at: CGPoint(x: 16, y: topY + CGFloat(fixedTop) - 82),
        withAttributes: [.font: NSFont.systemFont(ofSize: 16), .foregroundColor: NSColor.systemBlue])
      ("收入纳税明细" as NSString).draw(
        at: CGPoint(x: 164, y: topY + CGFloat(fixedTop) - 82),
        withAttributes: [.font: NSFont.boldSystemFont(ofSize: 17), .foregroundColor: NSColor.black])
      ("批量申诉" as NSString).draw(
        at: CGPoint(x: CGFloat(width - 84), y: topY + CGFloat(fixedTop) - 82),
        withAttributes: [.font: NSFont.systemFont(ofSize: 16), .foregroundColor: NSColor.systemBlue])
      c.setFillColor(red: 0.90, green: 0.91, blue: 0.93, alpha: 1)
      c.fill(CGRect(x: 0, y: topY + CGFloat(fixedTop) - 96, width: CGFloat(width), height: 1))
      // 4-row fixed summary card.
      let summaryRows = [
        ("个人所得税申报收入：", "976922.22元"),
        ("增值税申报收入：", "0.00元"),
        ("已申报个人所得税额：", "166005.49元"),
        ("已申报增值税及附加税费额：", "0.00元"),
      ]
      for (rowIdx, row) in summaryRows.enumerated() {
        let ry = topY + CGFloat(fixedTop) - 134 - CGFloat(rowIdx * 48)
        (row.0 as NSString).draw(
          at: CGPoint(x: 20, y: ry),
          withAttributes: [.font: NSFont.systemFont(ofSize: 15), .foregroundColor: NSColor.black])
        (row.1 as NSString).draw(
          at: CGPoint(x: CGFloat(width - 122), y: ry),
          withAttributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 15, weight: .medium), .foregroundColor: NSColor.black])
      }
      c.setFillColor(red: 0.94, green: 0.95, blue: 0.97, alpha: 1)
      c.fill(CGRect(x: 0, y: topY, width: CGFloat(width), height: 8))

      // Home indicator bottom bar.
      c.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
      c.fill(CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(fixedBottom)))
      c.setFillColor(red: 0.12, green: 0.12, blue: 0.14, alpha: 1)
      c.fill(CGRect(x: CGFloat(width / 2 - 70), y: 8, width: 140, height: 5))
      c.flush()
      NSGraphicsContext.restoreGraphicsState()
      return try r.image()
    }

    let expectedH = height + offsets.last!
    for shuffled in [[4, 1, 5, 0, 3, 2], [5, 4, 3, 2, 1, 0]] {
      let plan = try PhotoJoin(shuffled.map { frames[$0] }, mode: .scroll)
      XCTAssertEqual(plan.order.map { shuffled[$0] }, [0, 1, 2, 3, 4, 5], "order for \(shuffled)")
      XCTAssertTrue(plan.seams.allSatisfy(\.verified), "seams verified for \(shuffled)")
      XCTAssertEqual(try plan.render().height, expectedH, "height for \(shuffled)")
      for seam in plan.seams {
        XCTAssertLessThan(seam.head, height - 200)
      }
    }
  }
}
