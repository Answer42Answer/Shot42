import CoreGraphics

// A tiny, quantized palette, never a downsample of the redacted rectangle.
// Only opaque pixels in the final crop, outside ALL masks and padding, qualify.
struct MaskTones: Equatable {
  let low: UInt32
  let mid: UInt32
  let high: UInt32

  static func surroundings(
    of area: CGRect, in source: CGImage, crop: CGRect, excluding protected: [CGRect], light: Bool
  ) -> Self {
    let strips = [
      CGRect(x: area.minX, y: area.minY - 3, width: area.width, height: 1),
      CGRect(x: area.minX, y: area.maxY + 2, width: area.width, height: 1),
      CGRect(x: area.minX - 3, y: area.minY, width: 1, height: area.height),
      CGRect(x: area.maxX + 2, y: area.minY, width: 1, height: area.height),
    ]
    var total = SIMD3<Int>(repeating: 0)
    var weight = 0
    for strip in strips {
      // Reject the whole strip before obtaining pixels if any part is protected.
      guard crop.contains(strip), !protected.contains(where: { $0.intersects(strip) }),
        let piece = source.cropping(to: strip), let pixels = try? Raster(piece)
      else { continue }
      let count = pixels.w * pixels.h
      for i in stride(from: 0, to: count, by: max(1, count / 48)) {
        let p = pixels.bytes + i * 4
        guard p[3] == 255 else { continue }
        total &+= SIMD3(Int(p[0]), Int(p[1]), Int(p[2]))
        weight += 1
      }
    }
    // Fall back to a soft neutral palette for a full-image mask, transparency
    // or a completely surrounded box. Do not use a previous mask's colors.
    let average = weight > 0 ? total / weight : SIMD3(166, 177, 195)
    let luminance = (average.x * 3 + average.y * 6 + average.z) / 10
    let center = (light ? 138 : 84) + luminance * (light ? 91 : 122) / 255
    func color(_ offset: Int, blue: Int) -> UInt32 {
      func component(_ value: Int, _ bias: Int) -> UInt32 {
        let quantized = (value / 12) * 12
        let tint = (quantized - luminance) * 3 / 4
        return UInt32(max(30, min(light ? 250 : 239, center + offset + tint + bias)))
      }
      return (component(average.x, -blue) << 16)
        | (component(average.y, 0) << 8) | component(average.z, blue)
    }
    return MaskTones(
      low: color(light ? -52 : -77, blue: 10),
      mid: color(0, blue: 5), high: color(light ? 28 : 47, blue: 3))
  }
}

/// Round, opaque strokes use image coordinates throughout, including the final
/// flattened export. The bounding box only excludes pixels from palette sampling.
struct MaskStroke: Equatable {
  let points: [CGPoint]
  let radius: CGFloat

  var bounds: CGRect {
    let path = CGMutablePath()
    path.addLines(between: points)
    let box = points.count == 1 ? CGRect(origin: points[0], size: .zero) : path.boundingBoxOfPath
    return box.insetBy(dx: -radius, dy: -radius)
  }

  func fill(_ context: CGContext, tile: CGImage) {
    context.saveGState()
    defer { context.restoreGState() }
    context.setShouldAntialias(false)
    context.interpolationQuality = .none
    context.setBlendMode(.copy)
    if points.allSatisfy({ $0 == points[0] }) {
      context.addEllipse(
        in: CGRect(origin: points[0], size: .zero).insetBy(dx: -radius, dy: -radius))
    } else {
      context.addLines(between: points)
      context.setLineCap(.round)
      context.setLineJoin(.round)
      context.setLineWidth(radius * 2)
      context.replacePathWithStrokedPath()
    }
    context.clip()
    context.draw(
      tile, in: CGRect(x: 0, y: 0, width: tile.width, height: tile.height), byTiling: true)
  }
}

struct MaskPatch: Equatable {
  let area: CGRect
  let mask: Mask
  let tones: MaskTones?
  let stroke: MaskStroke?

  func texture() throws -> CGImage {
    let side = min(512, mask.step * 12)
    let raster = try Raster(side, side)
    try raster.cover(CGRect(x: 0, y: 0, width: side, height: side), mask, tones: tones)
    return try raster.image()
  }

  static func prepare(_ marks: [Mark], source: CGImage, scale: CGFloat, region: CGRect) -> [Self] {
    let masks = marks.filter { $0.tool == .mask }
    let strokes = masks.map { mark -> MaskStroke? in
      guard mark.brush else { return nil }
      return MaskStroke(
        points: mark.points.map { CGPoint(x: $0.x * scale, y: $0.y * scale) },
        radius: (mark.width / 2 + mark.mask.pad) * scale)
    }
    let boxes = masks.indices.map { i in
      strokes[i]?.bounds.integral.intersection(region)
        ?? masks[i].mask.bounds(masks[i].box, scale: scale, crop: region)
    }
    return masks.indices.map { i in
      let mark = masks[i]
      let box = boxes[i]
      let match = mark.mask.palette == .surround && !box.isEmpty && !box.isNull
      let tones =
        match
        ? MaskTones.surroundings(
          of: box, in: source, crop: region, excluding: boxes, light: mark.mask.light) : nil
      return Self(area: box, mask: mark.mask, tones: tones, stroke: strokes[i])
    }
  }
}
