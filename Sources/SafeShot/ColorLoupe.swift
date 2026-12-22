import AppKit
import os

enum ColorCopyFormat: Equatable {
  case hex
  case rgb
}

struct PixelColorSample: Equatable {
  let r: UInt8
  let g: UInt8
  let b: UInt8
  let pixelX: Int
  let pixelY: Int

  var hexString: String {
    String(format: "#%02X%02X%02X", r, g, b)
  }

  var rgbString: String {
    "rgb(\(r), \(g), \(b))"
  }

  var coordinateString: String {
    "\(pixelX), \(pixelY)"
  }

  var nsColor: NSColor {
    NSColor(
      srgbRed: CGFloat(r) / 255, green: CGFloat(g) / 255, blue: CGFloat(b) / 255, alpha: 1)
  }

  var colorName: String {
    Self.classifyName(r: r, g: g, b: b)
  }

  private final class ReusableSampler: @unchecked Sendable {
    let pixel: UnsafeMutablePointer<UInt8>
    let context: CGContext?
    init() {
      pixel = .allocate(capacity: 4)
      pixel.initialize(repeating: 0, count: 4)
      let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
      let ctx = CGContext(
        data: pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
        space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
      ctx?.interpolationQuality = .none
      context = ctx
    }
    deinit { pixel.deallocate() }
  }
  private static let sampler = OSAllocatedUnfairLock(initialState: ReusableSampler())

  static func sample(from image: CGImage, point: CGPoint, scale: CGFloat) -> PixelColorSample? {
    guard image.width > 0, image.height > 0, scale > 0 else { return nil }
    let px = max(0, min(image.width - 1, Int(floor(point.x * scale))))
    let py = max(0, min(image.height - 1, Int(floor(point.y * scale))))
    guard let pixelImage = image.cropping(to: CGRect(x: px, y: py, width: 1, height: 1))
    else { return nil }
    let rgb: (UInt8, UInt8, UInt8)? = sampler.withLock { s in
      guard let ctx = s.context else { return nil }
      s.pixel[0] = 0; s.pixel[1] = 0; s.pixel[2] = 0; s.pixel[3] = 255
      ctx.draw(pixelImage, in: CGRect(x: 0, y: 0, width: 1, height: 1))
      return (s.pixel[0], s.pixel[1], s.pixel[2])
    }
    guard let (r, g, b) = rgb else { return nil }
    return PixelColorSample(r: r, g: g, b: b, pixelX: px, pixelY: py)
  }

  static func classifyName(r: UInt8, g: UInt8, b: UInt8) -> String {
    ColorPaletteNames.classify(r: r, g: g, b: b)
  }
}

enum ColorLoupe {
  static let cols = 23
  static let rows = 11
  static let zoom: CGFloat = 8
  static let viewportSize = CGSize(width: CGFloat(cols) * zoom, height: CGFloat(rows) * zoom)
  static let hudHeight: CGFloat = 86
  static let cardSize = CGSize(width: viewportSize.width, height: viewportSize.height + hudHeight)

  static func cardFrame(at p: CGPoint, in bounds: CGRect) -> CGRect {
    let offset: CGFloat = 20
    let margin: CGFloat = 8
    var x = p.x - offset - cardSize.width
    if x < bounds.minX + margin {
      x = p.x + offset
    }
    var y = p.y - offset - cardSize.height
    if y < bounds.minY + margin {
      y = p.y + offset
    }
    let minX = bounds.minX + 4
    let maxX = max(minX, bounds.maxX - cardSize.width - 4)
    let minY = bounds.minY + 4
    let maxY = max(minY, bounds.maxY - cardSize.height - 4)
    return CGRect(
      x: floor(max(minX, min(maxX, x))),
      y: floor(max(minY, min(maxY, y))),
      width: cardSize.width,
      height: cardSize.height)
  }

  static func drawCrosshair(
    at p: CGPoint, in bounds: CGRect, context c: CGContext, coordinateText: String?
  ) {
    let cx = floor(p.x) + 0.5
    let cy = floor(p.y) + 0.5
    let gap: CGFloat = 5.5

    let path = CGMutablePath()
    if cx - gap > bounds.minX {
      path.move(to: CGPoint(x: bounds.minX, y: cy))
      path.addLine(to: CGPoint(x: cx - gap, y: cy))
    }
    if cx + gap < bounds.maxX {
      path.move(to: CGPoint(x: cx + gap, y: cy))
      path.addLine(to: CGPoint(x: bounds.maxX, y: cy))
    }
    if cy - gap > bounds.minY {
      path.move(to: CGPoint(x: cx, y: bounds.minY))
      path.addLine(to: CGPoint(x: cx, y: cy - gap))
    }
    if cy + gap < bounds.maxY {
      path.move(to: CGPoint(x: cx, y: cy + gap))
      path.addLine(to: CGPoint(x: cx, y: bounds.maxY))
    }

    // Subtle coordinate axis ticks near the cursor intersection.
    let tickHalf: CGFloat = 2.5
    for step in [CGFloat(18), 36, 54] {
      for sign in [CGFloat(-1), 1] {
        let tx = cx + sign * step
        if tx > bounds.minX + 2 && tx < bounds.maxX - 2 {
          path.move(to: CGPoint(x: tx, y: cy - tickHalf))
          path.addLine(to: CGPoint(x: tx, y: cy + tickHalf))
        }
        let ty = cy + sign * step
        if ty > bounds.minY + 2 && ty < bounds.maxY - 2 {
          path.move(to: CGPoint(x: cx - tickHalf, y: ty))
          path.addLine(to: CGPoint(x: cx + tickHalf, y: ty))
        }
      }
    }

    c.saveGState()
    c.setLineCap(.butt)
    c.addPath(path)
    c.setStrokeColor(NSColor.black.withAlphaComponent(0.38).cgColor)
    c.setLineWidth(1.6)
    c.strokePath()

    c.addPath(path)
    c.setStrokeColor(NSColor.white.withAlphaComponent(0.84).cgColor)
    c.setLineWidth(0.9)
    c.strokePath()
    c.restoreGState()

    if let coordinateText {
      let attrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .medium),
        .foregroundColor: NSColor.white,
      ]
      let textSize = (coordinateText as NSString).size(withAttributes: attrs)
      let pillW = ceil(textSize.width) + 14
      let pillH: CGFloat = 20
      var x = p.x - 14 - pillW
      if x < bounds.minX + 6 { x = p.x + 14 }
      var y = p.y - 14 - pillH
      if y < bounds.minY + 6 { y = p.y + 14 }
      let rect = CGRect(
        x: max(bounds.minX + 4, min(bounds.maxX - pillW - 4, floor(x))),
        y: max(bounds.minY + 4, min(bounds.maxY - pillH - 4, floor(y))),
        width: pillW, height: pillH)
      NSColor.black.withAlphaComponent(0.80).setFill()
      NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6).fill()
      NSColor.white.withAlphaComponent(0.24).setStroke()
      let border = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: 6, yRadius: 6)
      border.lineWidth = 1
      border.stroke()
      (coordinateText as NSString).draw(
        at: CGPoint(x: rect.minX + 7, y: rect.minY + floor((pillH - textSize.height) / 2)),
        withAttributes: attrs)
    }
  }

  private static let coordAttrsCached: [NSAttributedString.Key: Any] = [
    .font: NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .regular),
    .foregroundColor: NSColor.white.withAlphaComponent(0.54),
  ]
  private static let nameTruncPara: NSMutableParagraphStyle = {
    let p = NSMutableParagraphStyle()
    p.lineBreakMode = .byTruncatingTail
    return p
  }()
  private static let nameAttrs12: [NSAttributedString.Key: Any] = [
    .font: NSFont.systemFont(ofSize: 12, weight: .semibold),
    .foregroundColor: NSColor.white,
    .paragraphStyle: nameTruncPara,
  ]
  private static let nameAttrs105: [NSAttributedString.Key: Any] = [
    .font: NSFont.systemFont(ofSize: 10.5, weight: .semibold),
    .foregroundColor: NSColor.white,
    .paragraphStyle: nameTruncPara,
  ]
  private static let nameAttrs95: [NSAttributedString.Key: Any] = [
    .font: NSFont.systemFont(ofSize: 9.5, weight: .semibold),
    .foregroundColor: NSColor.white,
    .paragraphStyle: nameTruncPara,
  ]

  static func drawCard(
    at cursor: CGPoint, in bounds: CGRect, source: CGImage, scale: CGFloat,
    sample: PixelColorSample, showShortcuts: Bool, copiedFormat: ColorCopyFormat?,
    context c: CGContext, drawImage: (CGImage, CGRect, CGContext) -> Void
  ) {
    let box = cardFrame(at: cursor, in: bounds)
    let cornerRadius: CGFloat = 13
    let viewport = CGRect(
      x: box.minX, y: box.minY, width: viewportSize.width, height: viewportSize.height)
    let outerPath = CGPath(
      roundedRect: box, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)

    // Soft floating shadow behind card.
    c.saveGState()
    c.setShadow(
      offset: CGSize(width: 0, height: -4), blur: 12,
      color: NSColor.black.withAlphaComponent(0.42).cgColor)
    c.setFillColor(NSColor(calibratedWhite: 0.08, alpha: 0.94).cgColor)
    c.addPath(outerPath)
    c.fillPath()
    c.restoreGState()

    c.saveGState()
    c.addPath(outerPath)
    c.clip()

    // Base card fill.
    c.setFillColor(NSColor(calibratedWhite: 0.09, alpha: 0.94).cgColor)
    c.fill(box)

    // Top magnified pixel viewport.
    c.setFillColor(NSColor.black.cgColor)
    c.fill(viewport)
    let halfCols = cols / 2
    let halfRows = rows / 2
    let target = CGRect(
      x: CGFloat(sample.pixelX - halfCols), y: CGFloat(sample.pixelY - halfRows),
      width: CGFloat(cols), height: CGFloat(rows))
    let clipped = target.intersection(
      CGRect(x: 0, y: 0, width: source.width, height: source.height))
    if !clipped.isEmpty, let piece = source.cropping(to: clipped) {
      c.interpolationQuality = .none
      let dest = CGRect(
        x: viewport.minX + (clipped.minX - target.minX) * zoom,
        y: viewport.minY + (clipped.minY - target.minY) * zoom,
        width: clipped.width * zoom,
        height: clipped.height * zoom)
      drawImage(piece, dest, c)
    }

    // Subtle 1px pixel grid lines inside viewport.
    c.saveGState()
    let grid = CGMutablePath()
    for col in 1..<cols {
      let gx = viewport.minX + CGFloat(col) * zoom + 0.5
      grid.move(to: CGPoint(x: gx, y: viewport.minY))
      grid.addLine(to: CGPoint(x: gx, y: viewport.maxY))
    }
    for row in 1..<rows {
      let gy = viewport.minY + CGFloat(row) * zoom + 0.5
      grid.move(to: CGPoint(x: viewport.minX, y: gy))
      grid.addLine(to: CGPoint(x: viewport.maxX, y: gy))
    }
    c.addPath(grid)
    c.setStrokeColor(NSColor.white.withAlphaComponent(0.09).cgColor)
    c.setLineWidth(0.5)
    c.strokePath()
    c.restoreGState()

    // High-contrast center pixel reticle.
    let centerCell = CGRect(
      x: viewport.minX + CGFloat(halfCols) * zoom,
      y: viewport.minY + CGFloat(halfRows) * zoom,
      width: zoom, height: zoom)
    c.setStrokeColor(NSColor.black.withAlphaComponent(0.85).cgColor)
    c.setLineWidth(2.4)
    c.stroke(centerCell)
    c.setStrokeColor(NSColor.white.cgColor)
    c.setLineWidth(1.2)
    c.stroke(centerCell)

    // Divider between viewport and HUD.
    c.setFillColor(NSColor.white.withAlphaComponent(0.14).cgColor)
    c.fill(CGRect(x: box.minX, y: viewport.maxY, width: box.width, height: 1))

    // Bottom Color Inspector HUD.
    let hudX = box.minX + 10
    let hudRight = box.maxX - 10
    let hudTop = viewport.maxY

    // Row 1: Swatch + Color Name + Coordinates.
    let swatchRect = CGRect(x: hudX, y: hudTop + 9, width: 14, height: 14)
    let swatchPath = NSBezierPath(roundedRect: swatchRect, xRadius: 4, yRadius: 4)
    sample.nsColor.setFill()
    swatchPath.fill()
    NSColor.white.withAlphaComponent(0.38).setStroke()
    swatchPath.lineWidth = 1
    swatchPath.stroke()

    let coordStr = sample.coordinateString as NSString
    let coordSize = coordStr.size(withAttributes: coordAttrsCached)
    let availNameWidth = max(48, hudRight - coordSize.width - (swatchRect.maxX + 10))
    let colorStr = sample.colorName as NSString
    var chosenAttrs = nameAttrs12
    var nameSize = colorStr.size(withAttributes: chosenAttrs)
    if nameSize.width > availNameWidth {
      chosenAttrs = nameAttrs105
      nameSize = colorStr.size(withAttributes: chosenAttrs)
    }
    if nameSize.width > availNameWidth {
      chosenAttrs = nameAttrs95
      nameSize = colorStr.size(withAttributes: chosenAttrs)
    }
    colorStr.draw(
      in: CGRect(
        x: swatchRect.maxX + 6,
        y: hudTop + 9 + floor((14 - nameSize.height) / 2),
        width: availNameWidth,
        height: ceil(nameSize.height) + 1),
      withAttributes: chosenAttrs)
    coordStr.draw(
      at: CGPoint(x: hudRight - coordSize.width, y: hudTop + 10), withAttributes: coordAttrsCached)

    // Row 2: HEX + [H] or copied badge.
    drawColorRow(
      label: "HEX", value: sample.hexString, keyCap: "H",
      copied: copiedFormat == .hex, showShortcut: showShortcuts,
      left: hudX, right: hudRight, y: hudTop + 34, valueFontSize: 11.2)

    // Row 3: RGB + [R] or copied badge.
    drawColorRow(
      label: "RGB", value: sample.rgbString, keyCap: "R",
      copied: copiedFormat == .rgb, showShortcut: showShortcuts,
      left: hudX, right: hudRight, y: hudTop + 58, valueFontSize: 10.4)

    c.restoreGState()

    // Crisp outer glass border.
    NSColor.white.withAlphaComponent(0.28).setStroke()
    let border = NSBezierPath(
      roundedRect: box.insetBy(dx: 0.5, dy: 0.5), xRadius: cornerRadius, yRadius: cornerRadius)
    border.lineWidth = 1
    border.stroke()
  }

  private static func drawColorRow(
    label: String, value: String, keyCap: String, copied: Bool, showShortcut: Bool,
    left: CGFloat, right: CGFloat, y: CGFloat, valueFontSize: CGFloat
  ) {
    let accentGreen = NSColor(srgbRed: 0.29, green: 0.87, blue: 0.50, alpha: 1)
    let labelAttrs: [NSAttributedString.Key: Any] = [
      .font: NSFont.monospacedSystemFont(ofSize: 9.0, weight: .bold),
      .foregroundColor: NSColor.white.withAlphaComponent(0.46),
    ]
    (label as NSString).draw(at: CGPoint(x: left, y: y + 2.5), withAttributes: labelAttrs)

    let valueAttrs: [NSAttributedString.Key: Any] = [
      .font: NSFont.monospacedSystemFont(ofSize: valueFontSize, weight: .medium),
      .foregroundColor: copied ? accentGreen : NSColor.white.withAlphaComponent(0.95),
    ]
    let valueX = left + 26
    if copied {
      let badgeText = "✓ " + tr("已复制", "Copied")
      let badgeAttrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 10, weight: .semibold),
        .foregroundColor: accentGreen,
      ]
      let badgeSize = (badgeText as NSString).size(withAttributes: badgeAttrs)
      let pillW = ceil(badgeSize.width) + 10
      let pillH: CGFloat = 17
      let pillRect = CGRect(x: right - pillW, y: y - 0.5, width: pillW, height: pillH)
      accentGreen.withAlphaComponent(0.18).setFill()
      NSBezierPath(roundedRect: pillRect, xRadius: 5, yRadius: 5).fill()
      accentGreen.withAlphaComponent(0.50).setStroke()
      let pillBorder = NSBezierPath(roundedRect: pillRect.insetBy(dx: 0.5, dy: 0.5), xRadius: 5, yRadius: 5)
      pillBorder.lineWidth = 0.8
      pillBorder.stroke()
      (badgeText as NSString).draw(
        at: CGPoint(x: pillRect.minX + 5, y: pillRect.minY + floor((pillH - badgeSize.height) / 2)),
        withAttributes: badgeAttrs)

      let maxValueWidth = max(40, pillRect.minX - valueX - 4)
      (value as NSString).draw(
        in: CGRect(x: valueX, y: y + 0.5, width: maxValueWidth, height: 16),
        withAttributes: valueAttrs)
    } else {
      (value as NSString).draw(at: CGPoint(x: valueX, y: y + 0.5), withAttributes: valueAttrs)
      if showShortcut {
        let capRect = CGRect(x: right - 17, y: y, width: 17, height: 16)
        NSColor.white.withAlphaComponent(0.12).setFill()
        NSBezierPath(roundedRect: capRect, xRadius: 4, yRadius: 4).fill()
        NSColor.white.withAlphaComponent(0.28).setStroke()
        let capBorder = NSBezierPath(
          roundedRect: capRect.insetBy(dx: 0.5, dy: 0.5), xRadius: 4, yRadius: 4)
        capBorder.lineWidth = 0.8
        capBorder.stroke()
        let capAttrs: [NSAttributedString.Key: Any] = [
          .font: NSFont.monospacedSystemFont(ofSize: 9.5, weight: .bold),
          .foregroundColor: NSColor.white.withAlphaComponent(0.84),
        ]
        let capSize = (keyCap as NSString).size(withAttributes: capAttrs)
        (keyCap as NSString).draw(
          at: CGPoint(
            x: capRect.minX + floor((capRect.width - capSize.width) / 2),
            y: capRect.minY + floor((capRect.height - capSize.height) / 2)),
          withAttributes: capAttrs)
      }
    }
  }
}
