import AppKit
import SwiftUI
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

  // MARK: - 7. Coordinate Crosshair & Color-Picker Loupe

  func testPixelColorSampleExtractsExactSRGBFormatsAndColorNames() throws {
    let swatches: [(r: UInt8, g: UInt8, b: UInt8, hex: String, zh: String, en: String)] = [
      (255, 255, 255, "#FFFFFF", "纯白", "Pure White"),
      (0, 0, 0, "#000000", "纯黑", "Pure Black"),
      (128, 128, 128, "#808080", "中灰", "Gray"),
      (239, 68, 68, "#EF4444", "红色", "Red"),
      (56, 189, 248, "#38BDF8", "天蓝", "Sky Blue"),
      (37, 99, 235, "#2563EB", "蓝色", "Blue"),
      (34, 197, 94, "#22C55E", "绿色", "Green"),
      (251, 191, 36, "#FBBF24", "琥珀黄", "Amber"),
      (236, 72, 153, "#EC4899", "粉色", "Pink"),
      (120, 53, 15, "#78350F", "棕色", "Brown"),
    ]
    let stripeWidth = 20
    let height = 20
    let raster = try Raster(swatches.count * stripeWidth, height)
    for (i, swatch) in swatches.enumerated() {
      raster.context.setFillColor(
        red: CGFloat(swatch.r) / 255,
        green: CGFloat(swatch.g) / 255,
        blue: CGFloat(swatch.b) / 255,
        alpha: 1)
      raster.context.fill(
        CGRect(x: i * stripeWidth, y: 0, width: stripeWidth, height: height))
    }
    let image = try raster.image()

    for (i, swatch) in swatches.enumerated() {
      let pt = CGPoint(x: CGFloat(i * stripeWidth + 10) / 2, y: 5)
      let sample = try XCTUnwrap(PixelColorSample.sample(from: image, point: pt, scale: 2))
      XCTAssertEqual(sample.r, swatch.r)
      XCTAssertEqual(sample.g, swatch.g)
      XCTAssertEqual(sample.b, swatch.b)
      XCTAssertEqual(sample.hexString, swatch.hex)
      XCTAssertEqual(sample.rgbString, "rgb(\(swatch.r), \(swatch.g), \(swatch.b))")
      XCTAssertEqual(sample.coordinateString, "\(i * stripeWidth + 10), 10")
      XCTAssertTrue(
        sample.colorName == swatch.zh || sample.colorName == swatch.en,
        "Unexpected color name '\(sample.colorName)' for \(swatch.hex)")
    }
  }

  @MainActor func testPreCaptureRandHCopyColorsWhilePostCaptureSelectsTools() async throws {
    _ = NSApplication.shared
    let raster = try Raster(400, 300)
    raster.context.setFillColor(red: 37.0 / 255.0, green: 99.0 / 255.0, blue: 235.0 / 255.0, alpha: 1)
    raster.context.fill(CGRect(x: 0, y: 0, width: 400, height: 300))
    let canvas = CanvasView(try raster.image(), scale: 2, fixed: false)
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    canvas.textClipboard = board
    canvas.controls.tool = .select
    canvas.primePointer(at: CGPoint(x: 80, y: 60))

    func sendKey(_ chars: String, code: UInt16) throws {
      let event = try XCTUnwrap(
        NSEvent.keyEvent(
          with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
          windowNumber: 0, context: nil, characters: chars,
          charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code))
      canvas.keyDown(with: event)
    }

    // Pre-capture (crop.isEmpty): H copies HEX and R copies RGB without changing tool.
    XCTAssertTrue(canvas.crop.isEmpty)
    try sendKey("h", code: 4)
    XCTAssertEqual(board.string(forType: .string), "#2563EB")
    XCTAssertEqual(canvas.copiedColorFormat, .hex)
    XCTAssertEqual(canvas.controls.tool, .select)

    try sendKey("r", code: 15)
    XCTAssertEqual(board.string(forType: .string), "rgb(37, 99, 235)")
    XCTAssertEqual(canvas.copiedColorFormat, .rgb)
    XCTAssertEqual(canvas.controls.tool, .select)

    // Post-capture (!crop.isEmpty): R and H switch to Rect and Highlight tools as normal.
    canvas.crop = CGRect(x: 20, y: 20, width: 120, height: 90)
    try sendKey("r", code: 15)
    XCTAssertEqual(canvas.controls.tool, .rect)
    try sendKey("h", code: 4)
    XCTAssertEqual(canvas.controls.tool, .highlight)
  }

  @MainActor func testCrosshairAndLoupeRenderEvenWhenWindowHoverTargetIsActive() async throws {
    _ = NSApplication.shared
    let previousLoupe = UserDefaults.standard.object(forKey: "loupe")
    UserDefaults.standard.set(true, forKey: "loupe")
    defer {
      if let previousLoupe {
        UserDefaults.standard.set(previousLoupe, forKey: "loupe")
      } else {
        UserDefaults.standard.removeObject(forKey: "loupe")
      }
    }

    let raster = try Raster(1600, 1000)
    raster.context.setFillColor(red: 0.08, green: 0.10, blue: 0.14, alpha: 1)
    raster.context.fill(CGRect(x: 0, y: 0, width: 1600, height: 1000))
    let canvas = CanvasView(try raster.image(), scale: 2, fixed: false)
    canvas.windowTargets = [
      .init(id: 101, rect: CGRect(x: 0, y: 0, width: 800, height: 500), name: "DesktopWindow")
    ]
    canvas.pickWindow = { _ in }

    let cursor = CGPoint(x: 320, y: 260)
    canvas.primePointer(at: cursor)
    XCTAssertEqual(canvas.hoverTarget?.id, 101)

    let bitmap = try XCTUnwrap(canvas.bitmapImageRepForCachingDisplay(in: canvas.bounds))
    canvas.cacheDisplay(in: canvas.bounds, to: bitmap)
    let rendered = try Raster(XCTUnwrap(bitmap.cgImage))
    let sx = CGFloat(rendered.w) / canvas.bounds.width
    let sy = CGFloat(rendered.h) / canvas.bounds.height
    func luma(_ x: CGFloat, _ y: CGFloat) -> Int {
      let col = min(rendered.w - 1, max(0, Int(x * sx)))
      let row = min(rendered.h - 1, max(0, Int(y * sy)))
      let p = pixel(rendered, col, row)
      return (Int(p.0) + Int(p.1) + Int(p.2)) / 3
    }

    // Background far from crosshair & loupe stays dark; horizontal & vertical crosshair lines are bright.
    let bgLuma = luma(620, 410)
    let horizMax = (258...262).map { luma(620, CGFloat($0)) }.max() ?? 0
    let vertMax = (318...322).map { luma(CGFloat($0), 410) }.max() ?? 0
    XCTAssertGreaterThan(horizMax, bgLuma + 40)
    XCTAssertGreaterThan(vertMax, bgLuma + 40)

    // Loupe card sits at top-left of cursor by default and renders even when hoverTarget != nil.
    let card = canvas.loupeCardFrame(at: cursor)
    XCTAssertTrue(canvas.bounds.contains(card))
    XCTAssertLessThanOrEqual(card.maxX, cursor.x - 16)
    XCTAssertLessThanOrEqual(card.maxY, cursor.y - 16)
    let cardBorderLuma = luma(card.midX, card.minY + 0.5)
    XCTAssertGreaterThan(cardBorderLuma, bgLuma + 20)

    // Screen-edge flipping keeps the loupe card strictly inside bounds near top-left corner.
    let cornerCard = canvas.loupeCardFrame(at: CGPoint(x: 16, y: 16))
    XCTAssertTrue(canvas.bounds.contains(cornerCard))
    XCTAssertGreaterThan(cornerCard.minX, 16)
    XCTAssertGreaterThan(cornerCard.minY, 16)
  }

  // MARK: - 8. In-Place Window/Fullscreen Toolbar & Unified Snap

  @MainActor func testWindowAndFullscreenInPlaceToolbarPlacementAndSnap() async throws {
    _ = NSApplication.shared
    let screen = try XCTUnwrap(NSScreen.main)
    let raster = try Raster(1600, 1000)
    raster.context.setFillColor(red: 0.16, green: 0.20, blue: 0.26, alpha: 1)
    raster.context.fill(CGRect(x: 0, y: 0, width: 1600, height: 1000))
    let desktop = try raster.image()
    let canvas = CanvasView(desktop, scale: 2, fixed: false)
    let panel = ShotPanel(CGRect(origin: screen.visibleFrame.origin, size: canvas.bounds.size))
    panel.contentView = canvas
    defer { panel.orderOut(nil) }

    // 1. Fullscreen in-place selection locks crop, shows UI-only white frame, and centers toolbar at bottom.
    canvas.selectFullScreen()
    XCTAssertTrue(canvas.lockedCrop)
    XCTAssertTrue(canvas.locked)
    let toolbar = try XCTUnwrap(canvas.subviews.compactMap { $0 as? NSHostingView<Toolbar> }.first)
    XCTAssertFalse(toolbar.isHidden)
    XCTAssertEqual(toolbar.frame.midX, canvas.bounds.midX, accuracy: 1)
    XCTAssertGreaterThanOrEqual(toolbar.frame.maxY, canvas.bounds.maxY - 20)

    // Render fullscreen overlay and confirm crisp white border inside screen edge without altering export.
    let fullBitmap = try XCTUnwrap(canvas.bitmapImageRepForCachingDisplay(in: canvas.bounds))
    canvas.cacheDisplay(in: canvas.bounds, to: fullBitmap)
    let fullRendered = try Raster(XCTUnwrap(fullBitmap.cgImage))
    let fsx = CGFloat(fullRendered.w) / canvas.bounds.width
    let fsy = CGFloat(fullRendered.h) / canvas.bounds.height
    let fullEdge = pixel(fullRendered, Int(3 * fsx), Int(250 * fsy))
    XCTAssertGreaterThanOrEqual(fullEdge.0, 235)
    XCTAssertGreaterThanOrEqual(fullEdge.1, 235)
    XCTAssertGreaterThanOrEqual(fullEdge.2, 235)
    let fullExported = try Raster(canvas.result().image)
    let fullExportEdge = pixel(fullExported, 6, 500)
    XCTAssertLessThan(fullExportEdge.0, 90)

    // 2. Window in-place selection locks crop, shows UI-only white matte frame, and places toolbar below frame.
    let winRect = CGRect(x: 180, y: 90, width: 360, height: 220)
    let winRaster = try Raster(720, 440)
    winRaster.context.setFillColor(red: 0.14, green: 0.18, blue: 0.24, alpha: 1)
    winRaster.context.fill(CGRect(x: 0, y: 0, width: 720, height: 440))
    let winImage = try winRaster.image()
    canvas.selectWindow(winImage, source: ScrollSource(screen: screen, area: winRect) { winImage })
    XCTAssertTrue(canvas.lockedCrop)
    XCTAssertTrue(canvas.locked)
    XCTAssertEqual(canvas.crop, winRect)
    XCTAssertFalse(toolbar.isHidden)
    XCTAssertEqual(toolbar.frame.midX, winRect.midX, accuracy: 1)
    XCTAssertEqual(
      toolbar.frame.minY, winRect.maxY + SelectionOverlay.lockedMatteWidth + 8, accuracy: 1)

    // Dragging inside a locked window capture must not move or resize crop.
    func dragEvent(_ type: NSEvent.EventType, _ p: CGPoint) throws -> NSEvent {
      try XCTUnwrap(
        NSEvent.mouseEvent(
          with: type, location: canvas.convert(p, to: nil), modifierFlags: [], timestamp: 0,
          windowNumber: panel.windowNumber, context: nil, eventNumber: 1, clickCount: 1,
          pressure: 1))
    }
    canvas.mouseDown(with: try dragEvent(.leftMouseDown, CGPoint(x: 260, y: 180)))
    canvas.mouseDragged(with: try dragEvent(.leftMouseDragged, CGPoint(x: 340, y: 240)))
    canvas.mouseUp(with: try dragEvent(.leftMouseUp, CGPoint(x: 340, y: 240)))
    XCTAssertEqual(canvas.crop, winRect)

    // White matte frame renders outside winRect while exported image remains pure winImage.
    let winBitmap = try XCTUnwrap(canvas.bitmapImageRepForCachingDisplay(in: canvas.bounds))
    canvas.cacheDisplay(in: canvas.bounds, to: winBitmap)
    let winRendered = try Raster(XCTUnwrap(winBitmap.cgImage))
    let wsx = CGFloat(winRendered.w) / canvas.bounds.width
    let wsy = CGFloat(winRendered.h) / canvas.bounds.height
    let winMattePx = pixel(winRendered, Int((winRect.minX - 4) * wsx), Int(winRect.midY * wsy))
    XCTAssertGreaterThanOrEqual(winMattePx.0, 235)
    XCTAssertGreaterThanOrEqual(winMattePx.1, 235)
    XCTAssertGreaterThanOrEqual(winMattePx.2, 235)
    XCTAssertEqual(try canvas.result().png, try Raster.png(winImage))

    // 3. Window + Full Screen hover snapping on a fresh canvas:
    // hovering window selects window, hovering desktop selects Full Screen, Tab cycles, drag switches to area.
    let snapCanvas = CanvasView(desktop, scale: 2, fixed: false)
    panel.contentView = snapCanvas
    let app = SafeShotApp()
    defer { app.closeCapture() }
    app.panels = [panel]
    var pickedIDs: [CGWindowID] = []
    snapCanvas.windowTargets = [
      .init(id: 55, rect: winRect, name: "Notes"),
      .fullScreen(size: snapCanvas.bounds.size),
    ]
    snapCanvas.pickWindow = { id in
      pickedIDs.append(id)
      if id == kCGNullWindowID {
        snapCanvas.selectFullScreen()
      }
    }

    snapCanvas.trackWindow(at: CGPoint(x: 240, y: 160))
    XCTAssertEqual(snapCanvas.hoverTarget?.id, 55)

    // Tab cycles from overlapping window to Full Screen candidate.
    let tab = try XCTUnwrap(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
        windowNumber: panel.windowNumber, context: nil, characters: "\t",
        charactersIgnoringModifiers: "\t", isARepeat: false, keyCode: 48))
    snapCanvas.keyDown(with: tab)
    XCTAssertEqual(snapCanvas.hoverTarget?.id, kCGNullWindowID)

    // Hovering empty desktop outside all windows snaps straight to Full Screen.
    snapCanvas.trackWindow(at: CGPoint(x: 20, y: 20))
    XCTAssertEqual(snapCanvas.hoverTarget?.id, kCGNullWindowID)

    // Clicking on Full Screen locks crop = bounds in-place without opening floating editor.
    func mouse(_ type: NSEvent.EventType, _ p: CGPoint) throws -> NSEvent {
      try XCTUnwrap(
        NSEvent.mouseEvent(
          with: type, location: snapCanvas.convert(p, to: nil), modifierFlags: [], timestamp: 0,
          windowNumber: panel.windowNumber, context: nil, eventNumber: 1, clickCount: 1,
          pressure: 1))
    }
    snapCanvas.mouseDown(with: try mouse(.leftMouseDown, CGPoint(x: 20, y: 20)))
    snapCanvas.mouseUp(with: try mouse(.leftMouseUp, CGPoint(x: 21, y: 21)))
    XCTAssertEqual(pickedIDs, [kCGNullWindowID])
    XCTAssertEqual(snapCanvas.crop, snapCanvas.bounds)
    XCTAssertTrue(snapCanvas.lockedCrop)
    XCTAssertNil(app.editor)

    // Dragging >= 4 pt on a fresh aiming canvas cancels snap and creates an unlocked custom region selection.
    let dragCanvas = CanvasView(desktop, scale: 2, fixed: false)
    panel.contentView = dragCanvas
    dragCanvas.windowTargets = [
      .init(id: 55, rect: winRect, name: "Notes"),
      .fullScreen(size: dragCanvas.bounds.size),
    ]
    dragCanvas.pickWindow = { id in pickedIDs.append(id) }
    dragCanvas.trackWindow(at: CGPoint(x: 240, y: 160))
    XCTAssertEqual(dragCanvas.hoverTarget?.id, 55)
    func dragMouse(_ type: NSEvent.EventType, _ p: CGPoint) throws -> NSEvent {
      try XCTUnwrap(
        NSEvent.mouseEvent(
          with: type, location: dragCanvas.convert(p, to: nil), modifierFlags: [], timestamp: 0,
          windowNumber: panel.windowNumber, context: nil, eventNumber: 1, clickCount: 1,
          pressure: 1))
    }
    dragCanvas.mouseDown(with: try dragMouse(.leftMouseDown, CGPoint(x: 240, y: 160)))
    dragCanvas.mouseDragged(with: try dragMouse(.leftMouseDragged, CGPoint(x: 340, y: 250)))
    XCTAssertNil(dragCanvas.hoverTarget)
    dragCanvas.mouseUp(with: try dragMouse(.leftMouseUp, CGPoint(x: 340, y: 250)))
    XCTAssertEqual(pickedIDs, [kCGNullWindowID])
    XCTAssertFalse(dragCanvas.lockedCrop)
    XCTAssertEqual(dragCanvas.crop, CGRect(x: 240, y: 160, width: 100, height: 90))
  }

  // MARK: - 9. CleanShot-Style Quick Access Stack, Temporary Hide & Scroll Side-Preview

  @MainActor func testQuickAccessStacksMultipleShotsSupportsTemporaryHideAndDragProvider() async throws {
    _ = NSApplication.shared
    let app = SafeShotApp()
    app.presentShot = { panel, _ in XCTAssertFalse(panel.isVisible) }
    defer { app.clearQuick() }

    func makeSafe(red: CGFloat) throws -> SafeImage {
      let r = try Raster(320, 200)
      r.context.setFillColor(red: red, green: 0.3, blue: 0.5, alpha: 1)
      r.context.fill(CGRect(x: 0, y: 0, width: 320, height: 200))
      return try SafeImage(
        source: r.image(), crop: CGRect(x: 0, y: 0, width: 160, height: 100), scale: 2, marks: [])
    }

    let first = try makeSafe(red: 0.2)
    let second = try makeSafe(red: 0.5)
    let third = try makeSafe(red: 0.8)

    app.preview(first, "已复制")
    app.preview(second, "已复制")
    app.preview(third, "已复制")

    // Multi-image vertical stack keeps all 3 captures with newest on top.
    XCTAssertEqual(app.quickModel.items.count, 3)
    XCTAssertEqual(app.quickModel.items[0].safe.png, third.png)
    XCTAssertEqual(app.quickModel.items[1].safe.png, second.png)
    XCTAssertEqual(app.quickModel.items[2].safe.png, first.png)

    // Starting and cancelling a new capture preserves the existing stack.
    app.suspendQuickForCapture()
    XCTAssertNil(app.dismiss)
    app.closeCapture()
    XCTAssertEqual(app.quickModel.items.count, 3)

    // Dismissing one card leaves the remaining two in order.
    let middleID = app.quickModel.items[1].id
    app.quickModel.onAction?(middleID, "close")
    XCTAssertEqual(app.quickModel.items.count, 2)
    XCTAssertEqual(app.quickModel.items[0].safe.png, third.png)
    XCTAssertEqual(app.quickModel.items[1].safe.png, first.png)

    // Temporary hide collapses overlays, pauses auto-dismiss timer, and makes upper area click-through.
    let host = try XCTUnwrap(app.quick?.contentView as? QuickHostingView)
    host.layoutSubtreeIfNeeded()
    app.quickModel.setCollapsed(true)
    XCTAssertTrue(app.quickModel.isCollapsed)
    XCTAssertNil(app.dismiss)
    let upperPoint = CGPoint(x: host.bounds.midX, y: host.bounds.maxY - 24)
    XCTAssertNil(host.hitTest(upperPoint))
    let peekHit = app.quickModel.collapsedHitRect(in: host.bounds, isFlipped: host.isFlipped)
    XCTAssertTrue(host.bounds.contains(peekHit))

    // Expanding restores full stack visibility.
    app.quickModel.setCollapsed(false)
    XCTAssertFalse(app.quickModel.isCollapsed)

    // Drag provider supports PNG representation.
    let provider = third.provider()
    XCTAssertTrue(provider.hasItemConformingToTypeIdentifier("public.png"))
  }

  func testScrollPreviewLayoutPlacesLeftFlipsRightAndGrowsWithStitchedHeight() {
    let visible = CGRect(x: 0, y: 0, width: 1440, height: 900)
    let centeredOpening = CGRect(x: 420, y: 200, width: 520, height: 420)
    let shortFrame = ScrollPreviewLayout.panelFrame(
      opening: centeredOpening, visible: visible, imageSize: CGSize(width: 520, height: 220))
    let tallFrame = ScrollPreviewLayout.panelFrame(
      opening: centeredOpening, visible: visible, imageSize: CGSize(width: 520, height: 1100))

    // Prefers left of opening when space exists and grows taller as stitched height increases.
    XCTAssertLessThan(shortFrame.maxX, centeredOpening.minX)
    XCTAssertLessThan(tallFrame.maxX, centeredOpening.minX)
    XCTAssertGreaterThan(tallFrame.height, shortFrame.height + 120)
    XCTAssertTrue(visible.contains(shortFrame))
    XCTAssertTrue(visible.contains(tallFrame))

    // Flips to the right side when opening is flush with the left screen edge.
    let leftEdgeOpening = CGRect(x: 20, y: 200, width: 520, height: 420)
    let flippedFrame = ScrollPreviewLayout.panelFrame(
      opening: leftEdgeOpening, visible: visible, imageSize: CGSize(width: 520, height: 700))
    XCTAssertGreaterThan(flippedFrame.minX, leftEdgeOpening.maxX)
    XCTAssertTrue(visible.contains(flippedFrame))

    // Very tall stitched capture grows well beyond opening height up toward screen height.
    let veryTallFrame = ScrollPreviewLayout.panelFrame(
      opening: centeredOpening, visible: visible, imageSize: CGSize(width: 520, height: 3600))
    XCTAssertGreaterThan(veryTallFrame.height, centeredOpening.height + 160)
    XCTAssertTrue(visible.contains(veryTallFrame))
  }

  @MainActor func testScrollSessionPreviewPanelStaysBrightAboveCaptureShade() throws {
    _ = NSApplication.shared
    let screen = try XCTUnwrap(NSScreen.main)
    let crop = CGRect(x: 120, y: 120, width: 320, height: 240)
    let source = ScrollSource(screen: screen, area: crop) {
      try Raster(320, 240).image()
    }
    let session = ScrollSession(source: source)
    XCTAssertGreaterThan(session.previewPanel.level.rawValue, session.shade.level.rawValue)
    XCTAssertEqual(session.previewPanel.level, session.panel.level)
    XCTAssertEqual(session.previewPanel.alphaValue, 1)
    XCTAssertTrue(session.previewPanel.ignoresMouseEvents)
    XCTAssertFalse(session.previewPanel.canBecomeKey)
  }
}
