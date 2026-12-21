import AppKit
import UniformTypeIdentifiers
import XCTest

@testable import SafeShot

final class PrivacyTests: XCTestCase {
  let frame = CGRect(x: 0, y: 0, width: 64, height: 40)
  func mask(_ mode: Mode = .pixel) -> Mark {
    Mark(
      tool: .mask, points: [.init(x: 4.1, y: 4.5), .init(x: 21.01, y: 16.8)], width: 2,
      color: .black,
      mask: Mask(mode: mode, step: 8, pad: 0, light: false, seed: 771, palette: .iris))
  }
  func testEveryPixelAgainstTransparentEdgesAndOverlappingAnnotations() throws {
    for scale: CGFloat in [1, 1.25, 1.5, 2] {
      for mode in Mode.allCases {
        for palette in Palette.allCases {
          var m = mask(mode)
          m.mask.palette = palette
          m.mask.light = (palette.rawValue & 1) == 0
          var other = mask(.solid)
          other.points = [.init(x: 18, y: 9), .init(x: 24, y: 17)]
          let ink = Mark(
            tool: .highlight, points: [.zero, CGPoint(x: 24, y: 18)], width: 3, color: .yellow)
          let crop = CGRect(x: 5.2, y: 3.2, width: 19.6, height: 14.5)
          let c = CGRect(
            x: floor(5.2 * scale), y: floor(3.2 * scale),
            width: ceil(24.8 * scale) - floor(5.2 * scale),
            height: ceil(17.7 * scale) - floor(3.2 * scale))
          let hidden = CGRect(
            x: floor(4.1 * scale), y: floor(4.5 * scale),
            width: ceil(21.01 * scale) - floor(4.1 * scale),
            height: ceil(16.8 * scale) - floor(4.5 * scale))
          var first: Data?
          for value in [0, 128, 255] {
            let src = try Raster(64, 40)
            memset(src.bytes, 0, 64 * 40 * 4)
            for y in Int(hidden.minY)..<Int(hidden.maxY) {
              memset(
                src.bytes + (y * 64 + Int(hidden.minX)) * 4, Int32(value), Int(hidden.width) * 4)
            }
            let safe = try SafeImage(
              source: src.image(), crop: crop, scale: scale, marks: [m, other, ink])
            if let first { XCTAssertEqual(first, safe.png) } else { first = safe.png }
            let original = try XCTUnwrap(CGImageSourceCreateWithData(safe.png as CFData, nil))
            let decoded = try Raster(XCTUnwrap(CGImageSourceCreateImageAtIndex(original, 0, nil)))
            XCTAssertEqual(decoded.w, Int(c.width))
            XCTAssertEqual(decoded.h, Int(c.height))
            for y in 0..<decoded.h {
              for x in 0..<decoded.w
              where hidden.contains(CGPoint(x: c.minX + CGFloat(x), y: c.minY + CGFloat(y))) {
                if decoded.bytes[(y * decoded.w + x) * 4 + 3] != 255 {
                  XCTFail("Non-opaque pixel \(x),\(y)")
                  return
                }
              }
            }
          }
        }
      }
    }
  }
  func testMatchingPaletteUsesOnlyPublicPixelsIncludingWithLaterMasks() throws {
    let crop = CGRect(x: 3, y: 4, width: 94, height: 74)
    var a = mask()
    a.points = [CGPoint(x: 20, y: 20), CGPoint(x: 47, y: 43)]
    a.mask.palette = .surround
    a.mask.pad = 3
    var b = a
    b.mask.seed = 932
    b.points = [CGPoint(x: 45, y: 14), CGPoint(x: 66, y: 52)]
    let boxes = [a, b].map { $0.mask.bounds($0.box, scale: 1, crop: crop) }
    func render(_ hidden: UInt8, _ bg: (UInt8, UInt8, UInt8), _ marks: [Mark]) throws -> Raster {
      let r = try Raster(104, 90)
      for y in 0..<r.h {
        for x in 0..<r.w {
          let p = r.bytes + (r.w * y + x) * 4
          let xy = CGPoint(x: x, y: y)
          let secret = !crop.contains(xy) || boxes.contains(where: { $0.contains(xy) })
          p[0] = secret ? hidden : bg.0
          p[1] = secret ? hidden : bg.1
          p[2] = secret ? hidden : bg.2
          p[3] = 255
        }
      }
      return try Raster(Raster.render(r.image(), crop: crop, scale: 1, marks: marks))
    }
    for style in Mode.allCases {
      a.mask.mode = style
      for marks in [[a, b], [b, a]] {
        let blue = try render(0, (30, 135, 215), marks)
        let changed = try render(255, (30, 135, 215), marks)
        XCTAssertEqual(try Raster.png(blue.image()), try Raster.png(changed.image()))
        let red = try render(0, (220, 85, 42), marks)
        let offset = (blue.w * 21 + 22) * 4
        XCTAssertGreaterThan(blue.bytes[offset + 2], blue.bytes[offset])
        XCTAssertGreaterThan(red.bytes[offset], red.bytes[offset + 2])
        XCTAssertEqual(blue.bytes[offset + 3], 255)
      }
    }
    a.points = [crop.origin, CGPoint(x: crop.maxX, y: crop.maxY)]
    let fullA = try render(0, (255, 255, 255), [a])
    let fullB = try render(255, (0, 0, 0), [a])
    XCTAssertEqual(try Raster.png(fullA.image()), try Raster.png(fullB.image()))
  }

  func testRejectInvalidMasksAndRasterDimensions() throws {
    let image = try Raster(64, 40).image()
    var bad = mask()
    for step in [0, 129, Int.max] {
      bad.mask.step = step
      XCTAssertThrowsError(try SafeImage(source: image, crop: frame, scale: 1, marks: [bad]))
    }
    for points: [CGPoint] in [
      [], [.zero, .zero], [.zero, .init(x: CGFloat.nan, y: 10)],
      [.init(x: 65, y: 0), .init(x: 70, y: 8)],
    ] {
      bad = mask()
      bad.points = points
      XCTAssertThrowsError(try SafeImage(source: image, crop: frame, scale: 1, marks: [bad]))
    }
    XCTAssertThrowsError(try Raster(Int.max, Int.max))
    XCTAssertThrowsError(try Raster(0, 40))
  }
  @MainActor func testOnlyFlattenedPNGCrossesOutputBoundaries() async throws {
    let image = try Raster(64, 40)
    memset(image.bytes, 255, 64 * 40 * 4)
    let raw = NSMutableData()
    let dst = try XCTUnwrap(
      CGImageDestinationCreateWithData(raw, UTType.png.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(
      dst, try image.image(),
      [
        kCGImagePropertyPNGDictionary: [kCGImagePropertyPNGDescription: "FICTIONAL-METADATA"],
        kCGImagePropertyExifDictionary: [kCGImagePropertyExifUserComment: "FICTIONAL-METADATA"],
      ] as CFDictionary)
    XCTAssertTrue(CGImageDestinationFinalize(dst))
    XCTAssertNotNil((raw as Data).range(of: Data("FICTIONAL-METADATA".utf8)))
    let src = try XCTUnwrap(CGImageSourceCreateWithData(raw, nil))
    let safe = try SafeImage(
      source: XCTUnwrap(CGImageSourceCreateImageAtIndex(src, 0, nil)), crop: frame, scale: 1,
      marks: [mask()])
    let p = NSPasteboard.withUniqueName()
    defer { p.releaseGlobally() }
    try safe.copy(to: p)
    let namesOnBoard = Set((p.types ?? []).map(\.rawValue))
    XCTAssertTrue(namesOnBoard.contains("public.png"))
    XCTAssertTrue(
      namesOnBoard.isSubset(of: [
        "public.png", "Apple PNG pasteboard type",
        "public.tiff", "NeXT TIFF v4.0 pasteboard type",
      ]))
    if let tiff = p.data(forType: .tiff) {
      let source = try XCTUnwrap(CGImageSourceCreateWithData(tiff as CFData, nil))
      let converted = try Raster(XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil)))
      let expected = try Raster(safe.image)
      XCTAssertEqual(converted.w, expected.w)
      XCTAssertEqual(converted.h, expected.h)
      if converted.w == expected.w && converted.h == expected.h {
        XCTAssertEqual(memcmp(converted.bytes, expected.bytes, expected.w * expected.h * 4), 0)
      }
    }
    XCTAssertEqual(p.data(forType: .png), safe.png)
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(
      UUID().uuidString + ".png")
    defer { try? FileManager.default.removeItem(at: url) }
    try safe.write(to: url)
    XCTAssertEqual(try Data(contentsOf: url), safe.png)
    let provider = safe.provider()
    XCTAssertEqual(provider.registeredTypeIdentifiers, [UTType.png.identifier])
    let dropped: Data? = await withCheckedContinuation { c in
      _ = provider.loadDataRepresentation(forTypeIdentifier: UTType.png.identifier) { data, _ in
        c.resume(returning: data)
      }
    }
    XCTAssertEqual(dropped, safe.png)
    let pin = try Raster(safe.image)
    XCTAssertLessThan(pin.bytes[(64 * 6 + 6) * 4], 255)
    XCTAssertNil(safe.png.range(of: Data("FICTIONAL-METADATA".utf8)))
    var pos = 8
    var names = [String]()
    while pos + 12 <= safe.png.count {
      let n = safe.png[pos..<pos + 4].reduce(0) { $0 * 256 + Int($1) }
      names.append(String(decoding: safe.png[pos + 4..<pos + 8], as: UTF8.self))
      pos += n + 12
    }
    XCTAssertEqual(pos, safe.png.count)
    XCTAssertEqual(names.last, "IEND")
    XCTAssertTrue(
      Set(names).isSubset(of: [
        "IHDR", "IDAT", "IEND", "gAMA", "cHRM", "sRGB", "iCCP", "pHYs", "iDOT", "cICP",
      ]), "\(names)")
  }

  @MainActor func testSpotlightHighlightKeepsSelectedAreasBrightAndDimsRest() throws {
    let w = 120
    let h = 80
    let crop = CGRect(x: 0, y: 0, width: w, height: h)
    func makeSource(secret: UInt8) throws -> CGImage {
      let src = try Raster(w, h)
      for y in 0..<h {
        for x in 0..<w {
          let p = src.bytes + (y * w + x) * 4
          let inSecret = (80..<105).contains(x) && (50..<70).contains(y)
          let v: UInt8 = inSecret ? secret : 220
          p[0] = v
          p[1] = v
          p[2] = v
          p[3] = 255
        }
      }
      return try src.image()
    }
    func pixel(_ r: Raster, _ x: Int, _ y: Int) -> (UInt8, UInt8, UInt8, UInt8) {
      let p = r.bytes + (y * r.w + x) * 4
      return (p[0], p[1], p[2], p[3])
    }

    let source = try makeSource(secret: 220)
    let box1 = Mark(
      tool: .highlight, points: [CGPoint(x: 10, y: 10), CGPoint(x: 50, y: 40)], width: 3, color: .yellow)
    let single = try Raster(Raster.render(source, crop: crop, scale: 1, marks: [box1]))
    // Inside box stays bright.
    let insideSingle = pixel(single, 30, 25)
    XCTAssertEqual(insideSingle.0, 220)
    XCTAssertEqual(insideSingle.1, 220)
    XCTAssertEqual(insideSingle.2, 220)
    XCTAssertEqual(insideSingle.3, 255)
    // Outside box is dimmed (~220 * 0.45 = 99).
    let outsideSingle = pixel(single, 110, 10)
    XCTAssertGreaterThan(outsideSingle.0, 70)
    XCTAssertLessThan(outsideSingle.0, 120)
    XCTAssertEqual(outsideSingle.3, 255)

    // Two overlapping spotlight boxes keep both boxes AND their intersection bright,
    // while dimming outside pixels only once.
    let box2 = Mark(
      tool: .highlight, points: [CGPoint(x: 35, y: 25), CGPoint(x: 75, y: 55)], width: 3, color: .blue)
    let overlap = try Raster(Raster.render(source, crop: crop, scale: 1, marks: [box1, box2]))
    for pt in [(20, 20), (65, 45), (42, 32)] {
      let px = pixel(overlap, pt.0, pt.1)
      XCTAssertEqual(px.0, 220, "pt \(pt)")
      XCTAssertEqual(px.1, 220, "pt \(pt)")
      XCTAssertEqual(px.2, 220, "pt \(pt)")
      XCTAssertEqual(px.3, 255, "pt \(pt)")
    }
    let outsideOverlap = pixel(overlap, 110, 10)
    XCTAssertEqual(outsideOverlap.0, outsideSingle.0)
    XCTAssertEqual(outsideOverlap.1, outsideSingle.1)
    XCTAssertEqual(outsideOverlap.2, outsideSingle.2)

    // Foreground annotation stays bright over dimmed exterior; redaction mask wins opaquely.
    let line = Mark(
      tool: .line, points: [CGPoint(x: 100, y: 5), CGPoint(x: 100, y: 40)], width: 6,
      color: NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
    var redaction = mask(.solid)
    redaction.points = [CGPoint(x: 80, y: 50), CGPoint(x: 105, y: 70)]
    let layeredA = try Raster.render(
      makeSource(secret: 0), crop: crop, scale: 1, marks: [box1, line, redaction])
    let layeredB = try Raster.render(
      makeSource(secret: 255), crop: crop, scale: 1, marks: [box1, line, redaction])
    XCTAssertEqual(try Raster.png(layeredA), try Raster.png(layeredB))
    let layered = try Raster(layeredA)
    let linePx = pixel(layered, 100, 20)
    XCTAssertGreaterThan(linePx.0, 200)
    XCTAssertLessThan(linePx.1, 40)
    XCTAssertEqual(pixel(layered, 92, 60).3, 255)

    // Controls.showsAttributes is true for highlight so users can pick shape & opacity before and after drawing.
    let controls = Controls()
    controls.tool = .highlight
    controls.selection = nil
    XCTAssertTrue(controls.showsAttributes)
    controls.selection = .highlight
    XCTAssertTrue(controls.showsAttributes)
  }
}
