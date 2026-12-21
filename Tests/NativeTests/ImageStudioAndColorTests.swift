import AppKit
import XCTest

@testable import SafeShot

final class ImageStudioAndColorTests: XCTestCase {
  private func makeSolidImage(_ w: Int, _ h: Int, r: CGFloat, g: CGFloat, b: CGFloat) throws
    -> CGImage
  {
    let raster = try Raster(w, h)
    raster.context.setFillColor(red: r, green: g, blue: b, alpha: 1)
    raster.context.fill(CGRect(x: 0, y: 0, width: w, height: h))
    return try raster.image()
  }

  private func pixel(_ r: Raster, _ x: Int, _ y: Int) -> (UInt8, UInt8, UInt8, UInt8) {
    let i = (y * r.w + x) * 4
    return (r.bytes[i], r.bytes[i + 1], r.bytes[i + 2], r.bytes[i + 3])
  }

  // MARK: - 1. Rich Perceptual Color Naming (CIELAB + CIEDE2000)

  func testRichColorLexiconDistinguishesNuancedShades() {
    let cases: [(UInt8, UInt8, UInt8, String, String)] = [
      (0x8A, 0x9A, 0x86, "鼠尾草绿", "Sage Green"),
      (0x66, 0x88, 0xAA, "雾霾蓝", "Dusty Blue"),
      (0x00, 0x2F, 0xA7, "克莱因蓝", "Klein Blue"),
      (0xFF, 0xB7, 0xC5, "樱花粉", "Sakura Pink"),
      (0x30, 0xD5, 0xC8, "松石绿", "Turquoise"),
      (0xC2, 0xB2, 0x80, "沙漠金", "Sand"),
      (0xB5, 0x7E, 0xDC, "薰衣草紫", "Lavender"),
    ]
    for (r, g, b, expectedZh, expectedEn) in cases {
      let result = ColorPaletteNames.classify(r: r, g: g, b: b)
      XCTAssertEqual(
        result, tr(expectedZh, expectedEn),
        "Mismatch for #\(String(format: "%02X%02X%02X", r, g, b))")
    }
  }

  func testRichColorLexiconCoversBroadDistinctPaletteAcrossRGBCube() {
    var names = Set<String>()
    let steps = stride(from: 0, through: 255, by: 25)
    for r in steps {
      for g in steps {
        for b in steps {
          names.insert(ColorPaletteNames.classify(r: UInt8(r), g: UInt8(g), b: UInt8(b)))
        }
      }
    }
    XCTAssertGreaterThanOrEqual(names.count, 80, "Expected rich color vocabulary, got \(names.count)")
  }

  func testPixelColorSampleUsesRichLexiconAndFormatsCodes() {
    let sample = PixelColorSample(r: 0x8A, g: 0x9A, b: 0x86, pixelX: 320, pixelY: 180)
    XCTAssertEqual(sample.hexString, "#8A9A86")
    XCTAssertEqual(sample.rgbString, "rgb(138, 154, 134)")
    XCTAssertTrue(sample.colorName == "鼠尾草绿" || sample.colorName == "Sage Green")
  }

  // MARK: - 2. Screenshot Background Tool Engine

  func testNoneBackgroundIsPixelIdenticalToRawSafeImage() throws {
    let src = try makeSolidImage(200, 140, r: 0.2, g: 0.5, b: 0.8)
    let raw = try SafeImage(
      source: src, crop: CGRect(x: 0, y: 0, width: 100, height: 70), scale: 2, marks: [])
    let noneStyled = try SafeImage(
      source: src, crop: CGRect(x: 0, y: 0, width: 100, height: 70), scale: 2, marks: [],
      background: ImageBackgroundStyle(fill: .none))
    XCTAssertEqual(raw.image.width, noneStyled.image.width)
    XCTAssertEqual(raw.image.height, noneStyled.image.height)
    XCTAssertEqual(raw.png, noneStyled.png)
  }

  func testBackgroundFillTypesExpandCanvasAndRenderBackdrop() throws {
    let src = try makeSolidImage(200, 120, r: 0.96, g: 0.96, b: 0.98)
    let fills: [ImageBackdropFill] = [
      .appleSilk(0),
      .gradient(2),
      .blurred(.adaptiveShot),
      .solid(RGBAColor(r: 0.14, g: 0.22, b: 0.42)),
    ]
    for fill in fills {
      let style = ImageBackgroundStyle(
        fill: fill, padding: 36, inset: 10, autoBalance: false,
        cornerRadius: 16, shadow: 0.65, aspect: .auto)
      let out = try SafeImage(
        source: src, crop: CGRect(x: 0, y: 0, width: 100, height: 60), scale: 2, marks: [],
        background: style)
      // 200 + 2*(36+10)*2 = 384, 120 + 2*(36+10)*2 = 304
      XCTAssertEqual(out.image.width, 384, "Unexpected width for \(fill)")
      XCTAssertEqual(out.image.height, 304, "Unexpected height for \(fill)")
      let r = try Raster(out.image)
      // Outer corner pixel must be opaque backdrop
      XCTAssertEqual(pixel(r, 4, 4).3, 255)
      // Center pixel must remain near the original light screenshot color
      let center = pixel(r, r.w / 2, r.h / 2)
      XCTAssertGreaterThan(center.0, 220)
      XCTAssertGreaterThan(center.1, 220)
      XCTAssertGreaterThan(center.2, 230)
    }
  }

  func testBackgroundAspectRatioAndAutoBalance() throws {
    let src = try makeSolidImage(240, 120, r: 0.12, g: 0.14, b: 0.18)
    let square = ImageBackgroundStyle(
      fill: .appleSilk(2), padding: 30, inset: 12, autoBalance: true,
      cornerRadius: 14, shadow: 0.5, aspect: .s1x1)
    let squareImg = try ImageBackgroundRenderer.apply(square, to: src, scale: 2)
    XCTAssertEqual(squareImg.width, squareImg.height)

    let wide = ImageBackgroundStyle(
      fill: .gradient(0), padding: 30, inset: 0, autoBalance: false,
      cornerRadius: 12, shadow: 0.5, aspect: .w16x9)
    let wideImg = try ImageBackgroundRenderer.apply(wide, to: src, scale: 2)
    let ratio = CGFloat(wideImg.width) / CGFloat(wideImg.height)
    XCTAssertEqual(ratio, 16.0 / 9.0, accuracy: 0.02)
  }

  func testMaskedScreenshotFlattensRedactionWhileKeepingBackgroundEditable() throws {
    let src = try makeSolidImage(200, 120, r: 0.9, g: 0.2, b: 0.2)
    let mask = Mark(
      tool: .mask, points: [CGPoint(x: 10, y: 10), CGPoint(x: 60, y: 40)], width: 2, color: .black)
    let bg = ImageBackgroundStyle(fill: .appleSilk(1), padding: 28, cornerRadius: 14, shadow: 0.6)
    let safe = try SafeImage(
      source: src, crop: CGRect(x: 0, y: 0, width: 100, height: 60), scale: 2, marks: [mask],
      background: bg)
    let stamp = try XCTUnwrap(safe.stampLayers)
    XCTAssertTrue(stamp.marks.isEmpty)
    XCTAssertEqual(stamp.background, bg)
  }

  // MARK: - 3. Windowed Image Studio

  @MainActor func testEditOpensWindowedImageStudioWithDirectScrollViewAndExport() async throws {
    _ = NSApplication.shared
    let src = try makeSolidImage(320, 200, r: 0.2, g: 0.35, b: 0.55)
    let app = SafeShotApp()
    app.presentShot = { _, _ in }

    app.edit(src)

    let win = try XCTUnwrap(app.editor)
    XCTAssertTrue(win.styleMask.contains(.titled))
    XCTAssertTrue(win.styleMask.contains(.resizable))
    XCTAssertTrue(win.styleMask.contains(.closable))
    XCTAssertTrue(win.styleMask.contains(.miniaturizable))
    XCTAssertGreaterThanOrEqual(win.minSize.width, 860)
    XCTAssertGreaterThanOrEqual(win.minSize.height, 580)

    let workspace = try XCTUnwrap(win.contentView as? ImageStudioWorkspaceView)
    XCTAssertTrue(workspace.state.sidebarOpen)
    let scroll = try XCTUnwrap(win.contentView?.subviews.compactMap { $0 as? NSScrollView }.first)
    let canvas = try XCTUnwrap(scroll.documentView as? CanvasView)
    XCTAssertTrue(canvas.fixed)

    // Apply an Apple Silk wallpaper background and draw an arrow annotation
    canvas.controls.background = ImageBackgroundStyle(
      fill: .appleSilk(0), padding: 40, inset: 8, cornerRadius: 16, shadow: 0.6, aspect: .auto)
    canvas.commit(
      Mark(tool: .arrow, points: [CGPoint(x: 20, y: 20), CGPoint(x: 90, y: 60)], width: 4, color: .red))

    let exported = try canvas.result()
    XCTAssertGreaterThan(exported.image.width, src.width)
    XCTAssertGreaterThan(exported.image.height, src.height)

    // Escape closes the studio window cleanly
    win.escape?()
    XCTAssertNil(app.editor)
  }

  @MainActor func testQuickAccessEditTransitionsCardIntoWindowedStudio() async throws {
    _ = NSApplication.shared
    let src = try makeSolidImage(280, 180, r: 0.15, g: 0.5, b: 0.4)
    let safe = try SafeImage(
      source: src, crop: CGRect(x: 0, y: 0, width: 140, height: 90), scale: 2, marks: [])
    let app = SafeShotApp()
    app.presentShot = { _, _ in }

    app.preview(safe, "Saved")
    let item = try XCTUnwrap(app.quickModel.items.first)
    app.quickModel.onAction?(item.id, "edit")

    XCTAssertTrue(app.quickModel.items.isEmpty)
    let win = try XCTUnwrap(app.editor)
    XCTAssertTrue(win.styleMask.contains(.titled))
    XCTAssertTrue(win.styleMask.contains(.resizable))
    let workspace = try XCTUnwrap(win.contentView as? ImageStudioWorkspaceView)
    XCTAssertTrue(workspace.state.sidebarOpen)
    app.closeCapture()
    XCTAssertNil(app.editor)
  }
}
