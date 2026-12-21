import AppKit
import XCTest

@testable import SafeShot

final class DesktopEnhancementsTests: XCTestCase {
  private func pixel(_ r: Raster, _ x: Int, _ y: Int) -> (UInt8, UInt8, UInt8, UInt8) {
    let i = (y * r.w + x) * 4
    return (r.bytes[i], r.bytes[i + 1], r.bytes[i + 2], r.bytes[i + 3])
  }

  // MARK: - 1. Pinned Image Halo

  @MainActor func testPinnedImageDrawsLuminousHaloAndPassesThroughOuterFringe() async throws {
    _ = NSApplication.shared
    let raster = try Raster(240, 160)
    raster.context.setFillColor(red: 0.15, green: 0.25, blue: 0.45, alpha: 1)
    raster.context.fill(CGRect(x: 0, y: 0, width: 240, height: 160))
    let safe = try SafeImage(
      source: raster.image(), crop: CGRect(x: 0, y: 0, width: 120, height: 80), scale: 2, marks: [])

    let app = SafeShotApp()
    app.presentShot = { _, _ in }
    app.pin(safe)

    let panel = try XCTUnwrap(app.pins.values.first)
    let view = try XCTUnwrap(panel.contentView as? PinnedImage)
    XCTAssertFalse(panel.hasShadow)
    XCTAssertEqual(view.haloInset, PinnedImage.defaultHaloInset)
    XCTAssertEqual(
      panel.frame.size.width, 120 + 2 * PinnedImage.defaultHaloInset, accuracy: 1)
    XCTAssertEqual(
      panel.frame.size.height, 80 + 2 * PinnedImage.defaultHaloInset, accuracy: 1)
    XCTAssertEqual(view.imageRect.size.width, 120, accuracy: 1)
    XCTAssertEqual(view.imageRect.size.height, 80, accuracy: 1)

    view.layoutSubtreeIfNeeded()
    // Outer halo fringe passes mouse hits through, while image interior & buttons accept hits.
    XCTAssertNil(view.hitTest(CGPoint(x: 2, y: 2)))
    XCTAssertTrue(view.hitTest(CGPoint(x: view.imageRect.midX, y: view.imageRect.midY)) === view)

    let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
    view.cacheDisplay(in: view.bounds, to: bitmap)
    let rendered = try Raster(XCTUnwrap(bitmap.cgImage))
    let sx = CGFloat(rendered.w) / view.bounds.width
    let sy = CGFloat(rendered.h) / view.bounds.height

    // Just outside the left edge of imageRect should have visible glow pixels (alpha > 0).
    let haloX = Int((view.imageRect.minX - 4) * sx)
    let midY = Int(view.imageRect.midY * sy)
    XCTAssertGreaterThan(pixel(rendered, haloX, midY).3, 15)

    // Center of image should remain opaque.
    let centerX = Int(view.imageRect.midX * sx)
    XCTAssertEqual(pixel(rendered, centerX, midY).3, 255)
  }

  // MARK: - 2. Tool & Action Shortcuts

  @MainActor func testNumberAndActionShortcutsOnCanvas() async throws {
    _ = NSApplication.shared
    let canvas = try CanvasView(Raster(400, 300).image(), scale: 2, fixed: true)
    var outputs = [Output]()
    canvas.output = { outputs.append($0) }

    func sendKey(
      _ chars: String, code: UInt16, mods: NSEvent.ModifierFlags = []
    ) throws {
      let event = try XCTUnwrap(
        NSEvent.keyEvent(
          with: .keyDown, location: .zero, modifierFlags: mods, timestamp: 0,
          windowNumber: 0, context: nil, characters: chars,
          charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code))
      canvas.keyDown(with: event)
    }

    // 1..9, 0 select every tool in order.
    let ansiCodes: [UInt16] = [18, 19, 20, 21, 23, 22, 26, 28, 25, 29]
    for (idx, tool) in Tool.allCases.enumerated() {
      try sendKey(tool.numberKey, code: ansiCodes[idx])
      XCTAssertEqual(canvas.controls.tool, tool)
    }

    // Numpad key codes also switch tools cleanly.
    XCTAssertEqual(Tool.matchingShortcut("", keyCode: 86), .arrow)
    XCTAssertEqual(Tool.matchingShortcut("", keyCode: 82), .mask)

    // Return (36) and Numpad Enter (76) trigger .copy; Cmd+P triggers .pin.
    try sendKey("\r", code: 36)
    try sendKey("\r", code: 76)
    try sendKey("p", code: 35, mods: .command)
    XCTAssertEqual(outputs, [.copy, .copy, .pin])

    // Single-key E opens OCR; Esc closes OCR before cancelling capture.
    XCTAssertFalse(canvas.controls.ocrPresented)
    try sendKey("e", code: 14)
    XCTAssertTrue(canvas.controls.ocrPresented)
    try sendKey("\u{1b}", code: 53)
    XCTAssertFalse(canvas.controls.ocrPresented)
    XCTAssertEqual(outputs, [.copy, .copy, .pin])
  }

  // MARK: - 3. Curved Arrow & Line

  func testCurvedArrowAndLineGeometryAndHandlePromotion() throws {
    let start = CGPoint(x: 20, y: 80)
    let end = CGPoint(x: 180, y: 80)
    let pts = Mark.curvedInitialPoints(from: start, to: end)
    XCTAssertEqual(pts.count, 3)
    XCTAssertEqual(pts[1], CGPoint(x: 100, y: 80))

    var arrow = Mark(tool: .arrow, points: pts, width: 4, color: .red, curved: true)
    // 3 primary grips + 2 quarter-point insert handles.
    XCTAssertEqual(arrow.primaryGripCount, 3)
    XCTAssertEqual(arrow.grips.count, 5)

    // Bend middle control point upward to (100, 25).
    arrow = arrow.adjusted(1, to: CGPoint(x: 100, y: 25))
    let samples = arrow.sampledCurvePoints
    XCTAssertEqual(samples.first?.x ?? -1, start.x, accuracy: 0.01)
    XCTAssertEqual(samples.last?.x ?? -1, end.x, accuracy: 0.01)
    // Mid-sample passes directly through the dragged control point (100, 25).
    let midSample = samples[samples.count / 2]
    XCTAssertEqual(midSample.x, 100, accuracy: 0.5)
    XCTAssertEqual(midSample.y, 25, accuracy: 0.5)

    // Hit-testing follows the curved arc and misses empty chord space below.
    XCTAssertTrue(arrow.hit(CGPoint(x: 100, y: 25), slop: 3))
    XCTAssertFalse(arrow.hit(CGPoint(x: 100, y: 80), slop: 2))

    // Render curved arrow and ensure it paints pixels at the bent apex and nothing past the tip.
    // Raster's CGContext has a bottom-left origin while raw pixel rows are top-down.
    let raster = try Raster(220, 120)
    arrow.paint(raster.context)
    raster.context.flush()
    XCTAssertGreaterThan(pixel(raster, 100, 120 - 1 - 25).3, 180)
    XCTAssertEqual(pixel(raster, 184, 120 - 1 - 80).3, 0)

    // Dragging a quarter-point handle (index 3) promotes to a 4-point S-curve passing through all 4 points.
    let sCurve = arrow.adjusted(3, to: CGPoint(x: 60, y: 110))
    XCTAssertEqual(sCurve.points.count, 4)
    XCTAssertEqual(sCurve.primaryGripCount, 4)
    XCTAssertEqual(sCurve.grips.count, 4)
    XCTAssertTrue(sCurve.hit(CGPoint(x: 60, y: 110), slop: 3))
    XCTAssertTrue(sCurve.hit(CGPoint(x: 100, y: 25), slop: 3))
  }

  // MARK: - 4. Highlight Ellipse & Opacity

  func testHighlightSupportsEllipseShapeAndAdjustableOpacity() throws {
    let base = try Raster(140, 100)
    base.context.setFillColor(red: 200.0 / 255.0, green: 200.0 / 255.0, blue: 200.0 / 255.0, alpha: 1)
    base.context.fill(CGRect(x: 0, y: 0, width: 140, height: 100))
    let source = try base.image()
    let crop = CGRect(x: 0, y: 0, width: 140, height: 100)

    var ovalLight = Mark(
      tool: .highlight, points: [CGPoint(x: 20, y: 10), CGPoint(x: 120, y: 90)],
      width: 3, color: .yellow)
    ovalLight.highlightOval = true
    ovalLight.highlightOpacity = 0.25

    var ovalDark = ovalLight
    ovalDark.highlightOpacity = 0.80

    let renderedLight = try Raster(Raster.render(source, crop: crop, scale: 1, marks: [ovalLight]))
    let renderedDark = try Raster(Raster.render(source, crop: crop, scale: 1, marks: [ovalDark]))

    // Center of ellipse stays full bright (200) in both renders.
    XCTAssertEqual(pixel(renderedLight, 70, 50).0, 200)
    XCTAssertEqual(pixel(renderedDark, 70, 50).0, 200)

    // Bounding-box corner (22, 12) is OUTSIDE the ellipse, so it is dimmed!
    XCTAssertLessThan(pixel(renderedLight, 22, 12).0, 170)
    // Higher opacity dims exterior significantly darker than lower opacity.
    let extLight = pixel(renderedLight, 5, 5).0
    let extDark = pixel(renderedDark, 5, 5).0
    XCTAssertGreaterThan(Int(extLight) - Int(extDark), 80)

    // Hit-test respects ellipse silhouette.
    XCTAssertTrue(ovalLight.hit(CGPoint(x: 70, y: 50), slop: 0))
    XCTAssertFalse(ovalLight.hit(CGPoint(x: 21, y: 11), slop: 0))
  }

  // MARK: - 5. OCR Recognition & Redaction Privacy

  @MainActor func testOCRRecognizesTextAndExcludesRedactedMasks() async throws {
    _ = NSApplication.shared
    let width = 640
    let height = 220
    let raster = try Raster(width, height)
    raster.context.setFillColor(gray: 1, alpha: 1)
    raster.context.fill(CGRect(x: 0, y: 0, width: width, height: height))

    NSGraphicsContext.saveGraphicsState()
    let nsCtx = NSGraphicsContext(cgContext: raster.context, flipped: false)
    NSGraphicsContext.current = nsCtx
    let attrs: [NSAttributedString.Key: Any] = [
      .font: NSFont.boldSystemFont(ofSize: 42),
      .foregroundColor: NSColor.black,
    ]
    ("SAFE42" as NSString).draw(at: CGPoint(x: 40, y: 130), withAttributes: attrs)
    ("SECRET99" as NSString).draw(at: CGPoint(x: 40, y: 40), withAttributes: attrs)
    NSGraphicsContext.restoreGraphicsState()

    let image = try raster.image()
    let full = try await TextRecognizer.recognize(
      in: image, pointSize: CGSize(width: 320, height: 110))
    let fullText = full.formattedText(joinLines: false).uppercased()
    XCTAssertTrue(fullText.contains("SAFE42"), "Expected SAFE42 in OCR output: \(fullText)")
    XCTAssertTrue(fullText.contains("SECRET99"), "Expected SECRET99 in OCR output: \(fullText)")

    // Now cover "SECRET99" (bottom half in flipped CanvasView coordinates) with a .mask redaction.
    let canvas = CanvasView(image, scale: 2, fixed: true)
    var redaction = Mark(
      tool: .mask, points: [CGPoint(x: 10, y: 55), CGPoint(x: 260, y: 108)],
      width: 3, color: .black)
    redaction.mask = Mask(mode: .solid, step: 8, pad: 4, light: false, seed: 42, palette: .graphite)
    canvas.commit(redaction)

    let safeInput = try canvas.ocrInputImage()
    let redacted = try await TextRecognizer.recognize(in: safeInput, pointSize: canvas.crop.size)
    let redactedText = redacted.formattedText(joinLines: false).uppercased()
    XCTAssertTrue(redactedText.contains("SAFE42"), "Expected SAFE42 preserved: \(redactedText)")
    XCTAssertFalse(
      redactedText.contains("SECRET"), "Redacted text leaked into OCR: \(redactedText)")

    // Verify reading-order and joinLines formatting helper.
    let synthetic = OCRResult(blocks: [
      OCRBlock(id: 0, text: "第一行文字", rect: CGRect(x: 10, y: 10, width: 80, height: 16)),
      OCRBlock(id: 1, text: "接续内容", rect: CGRect(x: 10, y: 30, width: 70, height: 16)),
      OCRBlock(id: 2, text: "新段落", rect: CGRect(x: 10, y: 90, width: 50, height: 16)),
    ])
    XCTAssertEqual(synthetic.formattedText(joinLines: false), "第一行文字\n接续内容\n新段落")
    XCTAssertEqual(synthetic.formattedText(joinLines: true), "第一行文字接续内容\n\n新段落")
  }

  // MARK: - 6. White Matte Frame in Editor Stage

  @MainActor func testEditorMatteDrawsWhiteFrameAroundViewportWithoutAlteringExport() async throws {
    _ = NSApplication.shared
    let raster = try Raster(420, 220)
    raster.context.setFillColor(red: 0.12, green: 0.18, blue: 0.28, alpha: 1)
    raster.context.fill(CGRect(x: 0, y: 0, width: 420, height: 220))
    let canvas = CanvasView(try raster.image(), scale: 2, fixed: true)
    let original = try canvas.result().png

    let layout = EditorLayout(
      image: canvas.bounds.size, available: CGRect(x: 0, y: 0, width: 1050, height: 730))
    let panel = layout.makePanel(for: canvas)
    let matte = try XCTUnwrap(
      panel.contentView?.subviews.compactMap { $0 as? EditorMatte }.first)
    XCTAssertNil(matte.hitTest(layout.viewport.origin))
    XCTAssertEqual(matte.imageRect.size.width, layout.viewport.size.width, accuracy: 1)

    let bitmap = try XCTUnwrap(matte.bitmapImageRepForCachingDisplay(in: matte.bounds))
    matte.cacheDisplay(in: matte.bounds, to: bitmap)
    let pixels = try Raster(XCTUnwrap(bitmap.cgImage))
    func sample(_ x: CGFloat, _ y: CGFloat) -> (UInt8, UInt8, UInt8, UInt8) {
      let col = Int(x * CGFloat(pixels.w) / matte.bounds.width)
      let row = Int((matte.bounds.height - y) * CGFloat(pixels.h) / matte.bounds.height)
      return pixel(pixels, col, row)
    }

    // 4 pt outside the left/top edge of imageRect should be crisp white matte frame.
    let leftBorder = sample(matte.imageRect.minX - 4, matte.imageRect.midY)
    XCTAssertGreaterThanOrEqual(leftBorder.0, 240)
    XCTAssertGreaterThanOrEqual(leftBorder.1, 240)
    XCTAssertGreaterThanOrEqual(leftBorder.2, 240)
    XCTAssertGreaterThanOrEqual(leftBorder.3, 240)

    // Interior of imageRect stays completely transparent on EditorMatte and export is untouched.
    XCTAssertEqual(sample(matte.imageRect.midX, matte.imageRect.midY).3, 0)
    XCTAssertEqual(try canvas.result().png, original)
    XCTAssertFalse(panel.isVisible)
  }
}
