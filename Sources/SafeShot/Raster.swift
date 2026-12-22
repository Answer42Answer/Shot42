#if os(iOS)
import UIKit
typealias ShotColor = UIColor
typealias ShotFont = UIFont
#else
import AppKit
import Pixels
typealias ShotColor = NSColor
typealias ShotFont = NSFont
#endif
import ImageIO
import UniformTypeIdentifiers

enum ShotError: LocalizedError {
  case render, permission, lost, large, paste
  var errorDescription: String? {
    switch self {
    case .render: return tr("无法安全绘制这张图片，已停止导出。", "Could not render safely. Export stopped.")
    case .permission:
      return tr("请在「系统设置 → 隐私与安全性 → 录屏与系统录音」中将 Shot42 拖入列表完成授权，然后重新打开 Shot42。", "Drag Shot42 into System Settings → Privacy & Security → Screen & System Audio Recording, then reopen Shot42.")
    case .lost: return tr("没有找到目标窗口或屏幕。请重新截图。", "Window or display unavailable. Try another capture.")
    case .large: return tr("图像过大，请缩小范围或分段截图。", "Image too large. Choose a smaller area or split the capture.")
    case .paste: return tr("剪贴板暂不可用，请重试。", "Clipboard unavailable. Try again.")
    }
  }
}

enum Mode: Int, CaseIterable {
  case pixel, frost, solid, noise, stripe
  var label: String { [tr("像素", "Pixel"), tr("柔雾", "Mist"), tr("纯色", "Solid"), tr("颗粒", "Grain"), tr("斜纹", "Stripe")][rawValue] }
}
enum Palette: Int, CaseIterable {
  case surround = 4
  case iris = 0
  case graphite, sea, amber
  var name: String { [tr("紫罗兰", "Iris"), tr("石墨", "Graphite"), tr("海蓝", "Ocean"), tr("琥珀", "Amber"), tr("跟随周围", "Match surroundings")][rawValue] }
}

struct Mask: Equatable {
  var mode = Mode(rawValue: UserDefaults.standard.integer(forKey: "mode")) ?? .pixel
  var step = min(48, max(4, UserDefaults.standard.integer(forKey: "step")))
  var pad = CGFloat(min(32, max(0, UserDefaults.standard.integer(forKey: "pad"))))
  var light = UserDefaults.standard.bool(forKey: "light")
  var seed = UInt32.random(in: .min ... .max)
  var palette =
    Palette(
      rawValue: UserDefaults.standard.object(forKey: "palette") as? Int ?? Palette.surround.rawValue
    ) ?? .surround
  func bounds(_ rect: CGRect, scale: CGFloat, crop: CGRect) -> CGRect {
    rect.standardized.insetBy(dx: -max(pad, 0), dy: -max(pad, 0)).applying(
      .init(scaleX: scale, y: scale)
    ).integral.intersection(
      crop)
  }
}

enum Tool: String, CaseIterable {
  case select, rect, oval, arrow, line, pen, highlight, number, text, mask
  var index: Int { Self.allCases.firstIndex(of: self)! }
  var symbol: String {
    [
      "cursorarrow", "rectangle", "circle", "arrow.up.right", "line.diagonal", "pencil.tip",
      "rectangle.inset.filled", "1.circle", "t.square", "square.grid.3x3.fill",
    ][index]
  }
  var title: String { [tr("选区", "Select"), tr("矩形", "Rectangle"), tr("椭圆", "Ellipse"), tr("箭头", "Arrow"), tr("直线", "Line"), tr("画笔", "Pen"), tr("高亮", "Highlight"), tr("编号", "Number"), tr("文字", "Text"), tr("安全打码", "Redaction")][index] }
  var key: String { ["v", "r", "o", "a", "l", "p", "h", "n", "t", "m"][index] }
  var numberKey: String { ["1", "2", "3", "4", "5", "6", "7", "8", "9", "0"][index] }
  static func matchingShortcut(_ chars: String, keyCode: UInt16? = nil) -> Tool? {
    if let code = keyCode {
      let codeMap: [UInt16: Int] = [
        18: 0, 19: 1, 20: 2, 21: 3, 23: 4, 22: 5, 26: 6, 28: 7, 25: 8, 29: 9,
        83: 0, 84: 1, 85: 2, 86: 3, 87: 4, 88: 5, 89: 6, 91: 7, 92: 8, 82: 9,
      ]
      if let idx = codeMap[code], idx < allCases.count { return allCases[idx] }
    }
    let lowered = chars.lowercased()
    return allCases.first { $0.numberKey == lowered || $0.key == lowered }
  }
}
struct Mark: Equatable {
  var tool: Tool
  var points: [CGPoint]
  var width: CGFloat
  var color: ShotColor
  var text = ""
  var mask = Mask()
  var fontSize: CGFloat = 20
  var brush = false
  var curved = false
  var highlightOval = false
  var highlightOpacity: CGFloat = Mark.highlightDimAlpha
  var box: CGRect {
    let p = points[0]
    let q = points.last!
    return CGRect(x: min(p.x, q.x), y: min(p.y, q.y), width: abs(p.x - q.x), height: abs(p.y - q.y))
  }
  // One closed silhouette. A round stroke underneath the tip used to protrude
  // beyond the arrowhead, especially for short, heavy arrows.
  var arrowPath: CGPath {
    let path = CGMutablePath()
    guard let p = points.first, let q = points.last else { return path }
    let d = hypot(q.x - p.x, q.y - p.y)
    guard d > 0, width > 0 else { return path }
    let r = min(width / 2, d * 0.10)
    let head = min(d * 0.60, max(11, width * 4.25))
    let half = min(head * 0.48, max(5, width * 1.9))
    let neck = d - head * 0.81
    path.move(to: CGPoint(x: 0, y: -r))
    path.addLine(to: CGPoint(x: neck, y: -r))
    path.addLine(to: CGPoint(x: d - head, y: -half))
    path.addLine(to: CGPoint(x: d, y: 0))
    path.addLine(to: CGPoint(x: d - head, y: half))
    path.addLine(to: CGPoint(x: neck, y: r))
    path.addLine(to: CGPoint(x: 0, y: r))
    path.addArc(
      center: .zero, radius: r, startAngle: .pi / 2, endAngle: .pi * 1.5, clockwise: false)
    path.closeSubpath()
    var t = CGAffineTransform(translationX: p.x, y: p.y).rotated(by: atan2(q.y - p.y, q.x - p.x))
    return path.copy(using: &t) ?? CGMutablePath()
  }
  private var badgeInk: ShotColor {
    #if os(iOS)
    var brightness: CGFloat = 0, saturation: CGFloat = 1
    color.getHue(nil, saturation: &saturation, brightness: &brightness, alpha: nil)
    return brightness > 0.95 && saturation < 0.2 ? .black : .white
    #else
    let rgb = color.usingColorSpace(.sRGB)
    return (rgb?.brightnessComponent ?? 0) > 0.95 && (rgb?.saturationComponent ?? 1) < 0.2 ? .black : .white
    #endif
  }
  static let highlightDimAlpha: CGFloat = 0.55

  static func curvedInitialPoints(from p: CGPoint, to q: CGPoint) -> [CGPoint] {
    [p, CGPoint(x: (p.x + q.x) / 2, y: (p.y + q.y) / 2), q]
  }

  private func quadraticControlPoint() -> CGPoint {
    let p0 = points[0], p1 = points[1], p2 = points[2]
    return CGPoint(
      x: 2 * p1.x - 0.5 * (p0.x + p2.x),
      y: 2 * p1.y - 0.5 * (p0.y + p2.y))
  }

  private func quadraticPoint(at t: CGFloat) -> CGPoint {
    let p0 = points[0], c = quadraticControlPoint(), p2 = points[2]
    let u = 1 - t
    return CGPoint(
      x: u * u * p0.x + 2 * u * t * c.x + t * t * p2.x,
      y: u * u * p0.y + 2 * u * t * c.y + t * t * p2.y)
  }

  var curveMidpointHandles: [CGPoint] {
    guard (tool == .line || tool == .arrow), curved, points.count == 3 else { return [] }
    return [quadraticPoint(at: 0.25), quadraticPoint(at: 0.75)]
  }

  var sampledCurvePoints: [CGPoint] {
    guard !points.isEmpty else { return [] }
    guard curved, points.count >= 3 else { return [points[0], points.last!] }
    if points.count == 3 {
      let steps = 48
      return (0...steps).map { quadraticPoint(at: CGFloat($0) / CGFloat(steps)) }
    }
    // Centripetal Catmull-Rom (alpha = 0.5) passing through every control point without overshoot.
    let n = points.count
    let pFirst = CGPoint(x: 2 * points[0].x - points[1].x, y: 2 * points[0].y - points[1].y)
    let pLast = CGPoint(
      x: 2 * points[n - 1].x - points[n - 2].x, y: 2 * points[n - 1].y - points[n - 2].y)
    let ext = [pFirst] + points + [pLast]
    var out = [CGPoint]()
    let samplesPerSegment = 24
    for i in 0..<(n - 1) {
      let p0 = ext[i], p1 = ext[i + 1], p2 = ext[i + 2], p3 = ext[i + 3]
      func knot(_ a: CGPoint, _ b: CGPoint, _ prev: CGFloat) -> CGFloat {
        let d = hypot(b.x - a.x, b.y - a.y)
        return prev + max(1e-4, sqrt(d))
      }
      let t0: CGFloat = 0
      let t1 = knot(p0, p1, t0)
      let t2 = knot(p1, p2, t1)
      let t3 = knot(p2, p3, t2)
      let startStep = i == 0 ? 0 : 1
      for s in startStep...samplesPerSegment {
        let t = t1 + (t2 - t1) * CGFloat(s) / CGFloat(samplesPerSegment)
        func lerp(_ a: CGPoint, _ b: CGPoint, _ ta: CGFloat, _ tb: CGFloat) -> CGPoint {
          let w = (tb - ta) > 1e-6 ? (t - ta) / (tb - ta) : 0
          return CGPoint(x: a.x + (b.x - a.x) * w, y: a.y + (b.y - a.y) * w)
        }
        let a1 = lerp(p0, p1, t0, t1)
        let a2 = lerp(p1, p2, t1, t2)
        let a3 = lerp(p2, p3, t2, t3)
        let b1 = lerp(a1, a2, t0, t2)
        let b2 = lerp(a2, a3, t1, t3)
        out.append(lerp(b1, b2, t1, t2))
      }
    }
    return out
  }

  func curvedArrowGeometry() -> (shaft: [CGPoint], head: [CGPoint])? {
    let pts = sampledCurvePoints
    guard pts.count >= 2, width > 0 else { return nil }
    var dists = [CGFloat](repeating: 0, count: pts.count)
    for i in 1..<pts.count {
      dists[i] = dists[i - 1] + hypot(pts[i].x - pts[i - 1].x, pts[i].y - pts[i - 1].y)
    }
    let total = dists.last ?? 0
    guard total > 0.001 else { return nil }
    func point(at target: CGFloat) -> (point: CGPoint, index: Int) {
      if target <= 0 { return (pts[0], 0) }
      if target >= total { return (pts[pts.count - 1], pts.count - 1) }
      for i in 1..<pts.count where dists[i] >= target {
        let seg = dists[i] - dists[i - 1]
        let frac = seg > 1e-6 ? (target - dists[i - 1]) / seg : 0
        let a = pts[i - 1], b = pts[i]
        return (CGPoint(x: a.x + (b.x - a.x) * frac, y: a.y + (b.y - a.y) * frac), i - 1)
      }
      return (pts[pts.count - 1], pts.count - 1)
    }
    let headLen = min(total * 0.60, max(11, width * 4.25))
    let half = min(headLen * 0.48, max(5, width * 1.9))
    let neckDist = max(0, total - headLen * 0.75)
    let dirDist = max(0, total - headLen * 0.85)
    let tip = pts.last!
    let dirOrigin = point(at: dirDist).point
    let fallbackOrigin = pts[0]
    let useDir = hypot(tip.x - dirOrigin.x, tip.y - dirOrigin.y) > 1e-4
    let dx = useDir ? tip.x - dirOrigin.x : tip.x - fallbackOrigin.x
    let dy = useDir ? tip.y - dirOrigin.y : tip.y - fallbackOrigin.y
    let angle = atan2(dy, dx)
    let neck = point(at: neckDist)
    var shaft = Array(pts[0...neck.index])
    if shaft.last != neck.point { shaft.append(neck.point) }
    let t = CGAffineTransform(translationX: tip.x, y: tip.y).rotated(by: angle)
    let localHead = [
      CGPoint(x: 0, y: 0),
      CGPoint(x: -headLen, y: -half),
      CGPoint(x: -headLen * 0.81, y: 0),
      CGPoint(x: -headLen, y: half),
    ]
    let head = localHead.map { $0.applying(t) }
    return (shaft, head)
  }

  static func paintHighlights(_ marks: [Mark], in c: CGContext, bounds: CGRect) {
    let items = marks.filter { $0.tool == .highlight && !$0.box.isEmpty }
    guard !items.isEmpty, !bounds.isEmpty else { return }
    let rawAlpha = items.last?.highlightOpacity ?? highlightDimAlpha
    let alpha = rawAlpha.isFinite ? min(0.92, max(0.08, rawAlpha)) : highlightDimAlpha
    c.saveGState()
    for m in items {
      c.beginPath()
      c.addRect(bounds)
      if m.highlightOval {
        c.addEllipse(in: m.box)
      } else {
        c.addRect(m.box)
      }
      c.clip(using: .evenOdd)
    }
    c.setFillColor(CGColor(gray: 0, alpha: alpha))
    c.fill(bounds)
    c.restoreGState()
  }

  func paint(_ c: CGContext) {
    let p = points[0]
    let q = points.last!
    c.saveGState()
    defer { c.restoreGState() }
    c.setStrokeColor(color.cgColor)
    c.setFillColor(color.cgColor)
    c.setLineCap(.round)
    c.setLineJoin(.round)
    c.setLineWidth(width)
    switch tool {
    case .rect: c.stroke(box)
    case .oval: c.strokeEllipse(in: box)
    case .pen:
      c.addLines(between: points)
      c.strokePath()
    case .line:
      if curved && points.count >= 3 {
        c.addLines(between: sampledCurvePoints)
        c.strokePath()
      } else {
        c.move(to: p)
        c.addLine(to: q)
        c.strokePath()
      }
    case .arrow:
      if curved && points.count >= 3 {
        if let geom = curvedArrowGeometry() {
          if geom.shaft.count >= 2 {
            c.addLines(between: geom.shaft)
            c.strokePath()
          }
          c.addLines(between: geom.head)
          c.closePath()
          c.fillPath()
        }
      } else {
        c.addPath(arrowPath)
        c.fillPath()
      }
    case .number, .text:
      let isBadge = tool == .number
      let font = ShotFont.systemFont(
        ofSize: isBadge ? max(10, fontSize * 0.8) : fontSize, weight: .semibold)
      let attrs: [NSAttributedString.Key: Any] = [
        .font: font,
        .foregroundColor: isBadge ? badgeInk : color,
      ]
      let label = text as NSString
      let size = label.size(withAttributes: attrs)
      var origin = p
      if isBadge {
        let radius = max(size.width, size.height) / 2 + 5
        c.fillEllipse(
          in: CGRect(x: p.x - radius, y: p.y - radius, width: radius * 2, height: radius * 2))
        origin = CGPoint(x: p.x - size.width / 2, y: p.y - size.height / 2)
      }
      #if os(iOS)
      UIGraphicsPushContext(c)
      label.draw(at: origin, withAttributes: attrs)
      UIGraphicsPopContext()
      #else
      NSGraphicsContext.saveGraphicsState()
      NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: true)
      label.draw(at: origin, withAttributes: attrs)
      NSGraphicsContext.restoreGraphicsState()
      #endif
    default: break
    }
  }
}

// One canonical RGBA layout. No input data provider or metadata is handed to an output.
final class Raster {
  let context: CGContext
  var w: Int { context.width }
  var h: Int { context.height }
  var bytes: UnsafeMutablePointer<UInt8> { context.data!.assumingMemoryBound(to: UInt8.self) }
  static let limit = 36_000_000
  init(_ width: Int, _ height: Int) throws {
    guard width > 0, height > 0, width <= Self.limit / height else { throw ShotError.large }
    let format = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
    guard
      let c = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: format), c.data != nil
    else { throw ShotError.render }
    context = c
  }
  convenience init(_ image: CGImage) throws {
    try self.init(image.width, image.height)
    context.setBlendMode(.copy)
    context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
    context.setBlendMode(.normal)
  }
  func image() throws -> CGImage {
    guard let result = context.makeImage() else { throw ShotError.render }
    return result
  }
  func cover(_ rect: CGRect, _ mask: Mask, tones: MaskTones? = nil) throws {
    guard !rect.isNull, !rect.isEmpty, rect.integral == rect, (1...128).contains(mask.step),
      CGRect(x: 0, y: 0, width: w, height: h).contains(rect)
    else { throw ShotError.render }
    let x = Int32(rect.minX)
    let y = Int32(rect.minY)
    let width = Int32(rect.width)
    let height = Int32(rect.height)
    let mode = Int32(mask.mode.rawValue)
    let step = Int32(mask.step)
    let ok: Int32
    if let tones {
      ok = ss_fill_tones(
        bytes, Int32(w), Int32(h), x, y, width, height,
        mode, step, mask.seed, tones.low, tones.mid, tones.high)
    } else {
      let preset: Palette = mask.palette == .surround ? .graphite : mask.palette
      ok = ss_fill_palette(
        bytes, Int32(w), Int32(h), x, y, width, height,
        mode, step, mask.seed, mask.light ? 1 : 0, Int32(preset.rawValue))
    }
    guard ok == 1 else { throw ShotError.render }
  }
  static func render(_ source: CGImage, crop: CGRect, scale: CGFloat, marks: [Mark]) throws
    -> CGImage
  {
    guard scale.isFinite, scale > 0, !crop.isEmpty, !crop.isInfinite,
      marks.allSatisfy({ mark in
        !mark.points.isEmpty && mark.points.allSatisfy { $0.x.isFinite && $0.y.isFinite }
          && (mark.tool != .mask
            || (mark.mask.pad.isFinite && mark.mask.pad >= 0 &&
                (mark.brush ? mark.width.isFinite && mark.width > 0 :
                  mark.points.count == 2 && !mark.box.isEmpty && mark.box.intersects(crop))))
      })
    else { throw ShotError.render }
    let region = crop.applying(.init(scaleX: scale, y: scale)).integral.intersection(
      CGRect(x: 0, y: 0, width: source.width, height: source.height))
    guard !region.isEmpty, let clipped = source.cropping(to: region) else { throw ShotError.render }
    let out = try Raster(clipped)
    let covers = MaskPatch.prepare(marks, source: source, scale: scale, region: region)
    func coverAll() throws {
      for patch in covers {
        guard !patch.area.isNull, !patch.area.isEmpty else { throw ShotError.render }
        if let stroke = patch.stroke {
          let tile = try patch.texture()
          let context = out.context
          context.saveGState()
          context.translateBy(x: -region.minX, y: region.maxY)
          context.scaleBy(x: 1, y: -1)
          stroke.fill(context, tile: tile)
          context.restoreGState()
          context.flush()
        } else {
          try out.cover(
            patch.area.offsetBy(dx: -region.minX, dy: -region.minY),
            patch.mask, tones: patch.tones)
        }
      }
    }
    // Discard covered source pixels before any annotation can sample the bitmap.
    try coverAll()
    if marks.allSatisfy({ $0.tool == .mask }) { return try out.image() }
    let c = out.context
    c.saveGState()
    c.translateBy(x: -region.minX, y: region.maxY)
    c.scaleBy(x: scale, y: -scale)
    let highlightBounds = region.applying(.init(scaleX: 1 / scale, y: 1 / scale))
    Mark.paintHighlights(marks, in: c, bounds: highlightBounds)
    for mark in marks where mark.tool != .mask && mark.tool != .highlight { mark.paint(c) }
    c.restoreGState()
    // Last writer always wins. Use only opaque replacement pixels.
    c.flush()
    try coverAll()
    return try out.image()
  }
  static func png(_ image: CGImage) throws -> Data {
    let data = NSMutableData()
    guard
      let dest = CGImageDestinationCreateWithData(
        data as CFMutableData, UTType.png.identifier as CFString, 1, nil)
    else { throw ShotError.render }
    CGImageDestinationAddImage(dest, image, nil)
    guard CGImageDestinationFinalize(dest) else { throw ShotError.render }
    return try stripAncillaryChunks(data as Data)
  }

  // ImageIO can synthesize eXIf even for a fresh sRGB bitmap. Keep entire
  // chunks (including their CRC) only from our own single-frame encoder.
  private static func stripAncillaryChunks(_ data: Data) throws -> Data {
    let signature: [UInt8] = [137, 80, 78, 71, 13, 10, 26, 10]
    guard data.count >= 8, data.starts(with: signature) else { throw ShotError.render }
    var clean = Data()
    clean.reserveCapacity(data.count)
    clean.append(contentsOf: signature)
    var index = 8
    var pixels = false
    var droppedAny = false
    while index + 12 <= data.count {
      let b0 = Int(data[index])
      let b1 = Int(data[index + 1])
      let b2 = Int(data[index + 2])
      let b3 = Int(data[index + 3])
      let length = (b0 << 24) | (b1 << 16) | (b2 << 8) | b3
      let end = index + 12 + length
      guard end <= data.count else { throw ShotError.render }
      let t0 = data[index + 4], t1 = data[index + 5], t2 = data[index + 6], t3 = data[index + 7]
      let tagWord = (UInt32(t0) << 24) | (UInt32(t1) << 16) | (UInt32(t2) << 8) | UInt32(t3)
      if index == 8 && tagWord != 0x4948_4452 { throw ShotError.render } // IHDR
      let keep =
        tagWord == 0x4948_4452 || // IHDR
        tagWord == 0x504C_5445 || // PLTE
        tagWord == 0x7452_4E53 || // tRNS
        tagWord == 0x7352_4742 || // sRGB
        tagWord == 0x6741_4D41 || // gAMA
        tagWord == 0x6348_524D || // cHRM
        tagWord == 0x4944_4154 || // IDAT
        tagWord == 0x4945_4E44    // IEND
      if keep {
        if droppedAny { clean.append(data[index..<end]) }
      } else if t0 & 0x20 == 0 {
        throw ShotError.render
      } else {
        if !droppedAny {
          droppedAny = true
          clean.append(data[8..<index])
        }
      }
      if tagWord == 0x4944_4154 { pixels = true }
      if tagWord == 0x4945_4E44 && pixels && end == data.count {
        return droppedAny ? clean : data
      }
      index = end
    }
    throw ShotError.render
  }
}
