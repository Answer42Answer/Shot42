import AppKit
import ImageIO
import Pixels
import UniformTypeIdentifiers

enum ShotError: LocalizedError {
  case render, permission, lost, large, paste
  var errorDescription: String? {
    switch self {
    case .render: return "无法安全绘制这张图片，已停止导出。"
    case .permission: return "请在系统设置的「屏幕与系统录音」中允许 Safe Shot 访问屏幕，然后重新打开应用。"
    case .lost: return "没有找到目标窗口或屏幕。请重新截图。"
    case .large: return "图像过大，请缩小范围或分段截图。"
    case .paste: return "剪贴板暂不可用，请重试。"
    }
  }
}

enum Mode: Int, CaseIterable {
  case pixel, frost, solid, noise, stripe
  var label: String { ["像素", "柔雾", "纯色", "颗粒", "斜纹"][rawValue] }
}
struct Mask {
  var mode = Mode(rawValue: UserDefaults.standard.integer(forKey: "mode")) ?? .pixel
  var step = max(4, UserDefaults.standard.integer(forKey: "step"))
  var pad = CGFloat(UserDefaults.standard.integer(forKey: "pad"))
  var light = UserDefaults.standard.bool(forKey: "light")
  var seed = UInt32.random(in: .min ... .max)
  func bounds(_ rect: CGRect, scale: CGFloat, crop: CGRect) -> CGRect {
    rect.insetBy(dx: -pad, dy: -pad).applying(.init(scaleX: scale, y: scale)).integral.intersection(
      crop)
  }
}

enum Tool: String, CaseIterable {
  case select, rect, oval, arrow, line, pen, highlight, number, text, mask
  var index: Int { Self.allCases.firstIndex(of: self)! }
  var symbol: String {
    [
      "cursorarrow", "rectangle", "circle", "arrow.up.right", "line.diagonal", "pencil.tip",
      "highlighter", "1.circle", "textformat", "square.grid.3x3.fill",
    ][index]
  }
  var title: String { ["选区", "矩形", "椭圆", "箭头", "直线", "画笔", "高亮", "编号", "文字", "安全打码"][index] }
  var key: String { ["v", "r", "o", "a", "l", "p", "h", "n", "t", "m"][index] }
}
struct Mark {
  var tool: Tool
  var points: [CGPoint]
  var width: CGFloat
  var color: NSColor
  var text = ""
  var mask = Mask()
  var box: CGRect {
    let p = points[0]
    let q = points.last!
    return CGRect(x: min(p.x, q.x), y: min(p.y, q.y), width: abs(p.x - q.x), height: abs(p.y - q.y))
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
    case .line, .arrow:
      c.move(to: p)
      c.addLine(to: q)
      c.strokePath()
      if tool == .arrow {
        let a = atan2(q.y - p.y, q.x - p.x)
        let len = min(hypot(q.x - p.x, q.y - p.y) * 0.6, 10 + width * 2)
        c.move(to: q)
        for angle in [a - 0.46, a + 0.46] {
          c.addLine(to: CGPoint(x: q.x - len * cos(angle), y: q.y - len * sin(angle)))
        }
        c.closePath()
        c.fillPath()
      }
    case .highlight:
      c.setAlpha(0.34)
      c.fill(box)
    case .number, .text:
      let isBadge = tool == .number
      let font = NSFont.systemFont(ofSize: isBadge ? width + 12 : 13 + width * 2, weight: .semibold)
      let attrs: [NSAttributedString.Key: Any] = [
        .font: font, .foregroundColor: isBadge ? NSColor.white : color,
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
      NSGraphicsContext.saveGraphicsState()
      NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: true)
      label.draw(at: origin, withAttributes: attrs)
      NSGraphicsContext.restoreGraphicsState()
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
  func cover(_ rect: CGRect, _ mask: Mask) throws {
    guard !rect.isNull, !rect.isEmpty,
      ss_fill(
        bytes, Int32(w), Int32(h), Int32(rect.minX), Int32(rect.minY), Int32(rect.width),
        Int32(rect.height),
        Int32(mask.mode.rawValue), Int32(mask.step), mask.seed, mask.light ? 1 : 0) == 1
    else { throw ShotError.render }
  }
  static func render(_ source: CGImage, crop: CGRect, scale: CGFloat, marks: [Mark]) throws
    -> CGImage
  {
    let region = crop.applying(.init(scaleX: scale, y: scale)).integral.intersection(
      CGRect(x: 0, y: 0, width: source.width, height: source.height))
    guard !region.isEmpty, let clipped = source.cropping(to: region) else { throw ShotError.render }
    let out = try Raster(clipped)
    let c = out.context
    c.saveGState()
    c.translateBy(x: -region.minX, y: region.maxY)
    c.scaleBy(x: scale, y: -scale)
    for mark in marks where mark.tool != .mask { mark.paint(c) }
    c.restoreGState()
    // Last writer always wins. No interpolation, alpha blending or rounded edges.
    c.flush()
    for mark in marks where mark.tool == .mask {
      let area = mark.mask.bounds(mark.box, scale: scale, crop: region)
      if !area.isEmpty {
        try out.cover(area.offsetBy(dx: -region.minX, dy: -region.minY), mark.mask)
      }
    }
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
    return data as Data
  }
}
