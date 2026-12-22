import CoreGraphics
import Foundation
import ImageIO

#if os(macOS)
  import Pixels
#endif

enum JoinMode: String, CaseIterable, Identifiable {
  case scroll, vertical, horizontal
  var id: Self { self }
  var label: String {
    switch self {
    case .scroll: tr("自动长截图", "Auto stitch")
    case .vertical: tr("纵向拼接", "Vertical")
    case .horizontal: tr("横向拼接", "Horizontal")
    }
  }
  var symbol: String {
    switch self {
    case .scroll: "wand.and.stars"
    case .vertical: "rectangle.split.1x2"
    case .horizontal: "rectangle.split.2x1"
    }
  }
}

/// Native row coordinates. Each seam owns two independent edges: a sticky
/// footer belongs to the preceding image, a sticky header to the next.
struct JoinSeam: Equatable {
  var tail = 0
  var head = 0
  var verified = false
  static func match(_ a: Raster, _ b: Raster) -> Self {
    guard a.w == b.w, a.h == b.h else { return Self() }
    var cut: Int32 = 0
    let d = Int(ss_scroll_match(a.bytes, b.bytes, Int32(a.w), Int32(a.h), &cut))
    guard d > 0, Int(cut) >= d, cut < a.h else { return Self() }
    return Self(tail: a.h - Int(cut), head: Int(cut) - d, verified: true)
  }
}

private struct PhotoMatch {
  let seam: JoinSeam
  let delta: Int
  let minHead: Int
  let maxHead: Int
  let score: Double
}

/// Compact RGB888 analysis buffer at native vertical resolution so large
/// fixed headers, changing status bars, and floating overlays can be masked
/// cleanly without retaining full RGBA bitmaps for every screenshot.
private struct PageSample {
  let width: Int
  let height: Int
  let sampleWidth: Int
  let rgb: [UInt8]

  init(_ image: CGImage, maxWidth: Int) throws {
    width = image.width
    height = image.height
    let targetW = max(min(image.width, 32), min(image.width, maxWidth))
    sampleWidth = targetW
    let pixels = try Raster(targetW, height)
    pixels.context.interpolationQuality = .medium
    pixels.context.draw(image, in: CGRect(x: 0, y: 0, width: targetW, height: height))
    let count = targetW * height
    var packed = [UInt8](repeating: 0, count: count * 3)
    packed.withUnsafeMutableBufferPointer { dst in
      guard let out = dst.baseAddress else { return }
      let src = pixels.bytes
      for i in 0..<count {
        out[i * 3] = src[i * 4]
        out[i * 3 + 1] = src[i * 4 + 1]
        out[i * 3 + 2] = src[i * 4 + 2]
      }
    }
    rgb = packed
  }

  func match(to next: Self) -> PhotoMatch? {
    guard width == next.width, sampleWidth == next.sampleWidth else { return nil }
    var result = SSPhotoMatch()
    let status = rgb.withUnsafeBufferPointer { aBuf in
      next.rgb.withUnsafeBufferPointer { bBuf in
        ss_photo_match(
          aBuf.baseAddress, Int32(height), bBuf.baseAddress, Int32(next.height),
          Int32(sampleWidth), &result)
      }
    }
    guard status == 1, result.delta > 0 else { return nil }
    return PhotoMatch(
      seam: JoinSeam(tail: Int(result.tail), head: Int(result.head), verified: true),
      delta: Int(result.delta),
      minHead: Int(result.min_head),
      maxHead: Int(result.max_head),
      score: result.score)
  }
}

struct PhotoJoin {
  let input: [CGImage]
  let mode: JoinMode
  private(set) var order: [Int]
  var images: [CGImage] { order.map { input[$0] } }
  var seams: [JoinSeam]
  private var matches: [Int: PhotoMatch] = [:]
  var horizontal: Bool { mode == .horizontal }
  var sortedAutomatically: Bool { mode == .scroll && order != Array(input.indices) }
  private func pair(_ a: Int, _ b: Int) -> Int { a * input.count + b }
  init(_ images: [CGImage], mode: JoinMode) throws {
    guard !images.isEmpty else { throw ShotError.render }
    input = images
    self.mode = mode
    order = Array(images.indices)
    seams = Array(repeating: JoinSeam(verified: mode != .scroll), count: images.count - 1)
    guard mode == .scroll, images.count > 1 else { return }
    let maxWidth = images.count <= 10 ? 320 : (images.count <= 20 ? 256 : 192)
    let samples = try images.map { image in
      try Task.checkCancellation()
      return try PageSample(image, maxWidth: maxWidth)
    }
    struct Link {
      let a: Int
      let b: Int
      let distance: Int
      let score: Double
    }
    var workPairs = [(Int, Int)]()
    workPairs.reserveCapacity(images.count * (images.count - 1))
    for a in images.indices {
      for b in images.indices where a != b && images[a].width == images[b].width {
        workPairs.append((a, b))
      }
    }
    try Task.checkCancellation()
    var results = [PhotoMatch?](repeating: nil, count: workPairs.count)
    if workPairs.count >= 2 {
      let workCopy = workPairs
      results.withUnsafeMutableBufferPointer { buf in
        DispatchQueue.concurrentPerform(iterations: workCopy.count) { idx in
          let (a, b) = workCopy[idx]
          if let found = samples[a].match(to: samples[b]), found.delta > 0 {
            buf[idx] = found
          }
        }
      }
    } else if let (a, b) = workPairs.first,
      let found = samples[a].match(to: samples[b]), found.delta > 0
    {
      results[0] = found
    }
    try Task.checkCancellation()
    var links = [Link]()
    links.reserveCapacity(workPairs.count)
    for (idx, (a, b)) in workPairs.enumerated() {
      guard let found = results[idx] else { continue }
      matches[pair(a, b)] = found
      links.append(Link(a: a, b: b, distance: found.delta, score: found.score))
    }
    // Resolve opposite-direction conflicts by keeping the better-scoring match
    // (tie-breaking toward the user's earlier selection order).
    for a in images.indices {
      for b in (a + 1)..<images.count {
        guard let forward = matches[pair(a, b)], let reverse = matches[pair(b, a)] else {
          continue
        }
        if reverse.score < forward.score {
          matches.removeValue(forKey: pair(a, b))
        } else {
          matches.removeValue(forKey: pair(b, a))
        }
      }
    }
    links.removeAll { matches[pair($0.a, $0.b)] == nil }
    links.sort {
      let t0 = $0.score <= 0.06 ? 0 : 1
      let t1 = $1.score <= 0.06 ? 0 : 1
      return (t0, $0.distance, $0.score, $0.a, $0.b) < (t1, $1.distance, $1.score, $1.a, $1.b)
    }
    var chains = images.indices.map { [$0] }
    for link in links {
      guard let left = chains.firstIndex(where: { $0.last == link.a }),
        let right = chains.firstIndex(where: { $0.first == link.b }), left != right
      else { continue }
      let joined = chains[left] + chains[right]
      chains[left] = joined
      chains.remove(at: right)
    }
    // Keep disconnected pieces in their selected order relative to each other.
    let arranged = chains.sorted { $0.min()! < $1.min()! }.flatMap { $0 }
    reorder(arranged)
  }

  mutating func reorder(_ newOrder: [Int]) {
    guard newOrder.count == order.count, Set(newOrder) == Set(order) else { return }
    var kept = [Int: JoinSeam]()
    for i in seams.indices {
      if seams[i].verified { kept[pair(order[i], order[i + 1])] = seams[i] }
    }
    order = newOrder
    for i in seams.indices {
      let key = pair(order[i], order[i + 1])
      let proposed = kept[key] ?? matches[key]?.seam ?? JoinSeam(verified: mode != .scroll)
      seams[i] = JoinSeam()
      let available = axisLength(i) - head(i)
      if proposed.tail < available && proposed.head < axisLength(i + 1) {
        seams[i] = proposed
      } else if let info = matches[key], proposed.tail >= available {
        let minCut = head(i) + 1
        let neededHead = minCut - info.delta
        if neededHead >= info.minHead && neededHead <= info.maxHead {
          let adjustedHead = min(info.maxHead, max(neededHead, info.minHead))
          let adjustedTail = axisLength(i) - (adjustedHead + info.delta)
          if adjustedTail >= 0 && adjustedTail < available && adjustedHead < axisLength(i + 1) {
            seams[i] = JoinSeam(tail: adjustedTail, head: adjustedHead, verified: true)
          }
        }
      }
    }
  }
  func axisLength(_ i: Int) -> Int { horizontal ? input[order[i]].width : input[order[i]].height }
  func head(_ i: Int) -> Int { i == 0 ? 0 : seams[i - 1].head }
  func tail(_ i: Int) -> Int { i == seams.count ? 0 : seams[i].tail }
  func region(_ i: Int) -> CGRect {
    let image = input[order[i]]
    let start = head(i)
    let end = tail(i)
    return horizontal
      ? CGRect(x: start, y: 0, width: image.width - start - end, height: image.height)
      : CGRect(x: 0, y: start, width: image.width, height: image.height - start - end)
  }
  func limit(at i: Int, before: Bool) -> Int {
    before ? axisLength(i) - head(i) - 1 : axisLength(i + 1) - tail(i + 1) - 1
  }
  /// Pushing the upper/left image toward the seam hides its trailing pixels.
  /// Pushing the lower/right image the opposite way hides its leading pixels.
  func pushed(_ initial: JoinSeam, at i: Int, before: Bool, pixels: Int) -> JoinSeam {
    var result = initial
    if before {
      result.tail = min(limit(at: i, before: true), max(0, initial.tail + pixels))
    } else {
      result.head = min(limit(at: i, before: false), max(0, initial.head - pixels))
    }
    result.verified = true
    return result
  }
  func render(maxPixels: Int = Raster.limit) throws -> CGImage {
    let images = self.images
    guard maxPixels > 0, seams.count == images.count - 1,
      seams.allSatisfy({ $0.head >= 0 && $0.tail >= 0 })
    else { throw ShotError.render }
    if images.count == 1, images[0].width <= maxPixels / images[0].height { return images[0] }
    let horizontal = mode == .horizontal
    let parts = images.indices.map(region)
    guard parts.allSatisfy({ $0.size.height > 0 && $0.minY >= 0 }) else { throw ShotError.render }
    let across = parts.map { horizontal ? $0.height : $0.width }.max()!
    let ratios = parts.map { horizontal ? $0.width / $0.height : $0.height / $0.width }
    let total = ratios.reduce(0, +)
    let scale = min(across, floor(sqrt(CGFloat(maxPixels) / total)), floor(32000 / total), 32000)
    guard scale >= 1 else { throw ShotError.large }
    let length = Int(floor(total * scale + 1e-7))
    let out = try Raster(horizontal ? length : Int(scale), horizontal ? Int(scale) : length)
    out.context.interpolationQuality = .high
    var offset = 0
    var extent: CGFloat = 0
    for i in images.indices {
      try Task.checkCancellation()
      extent += ratios[i]
      let end = i == images.count - 1 ? length : Int(floor(scale * extent + 1e-7))
      guard end > offset, let piece = images[i].cropping(to: parts[i]) else {
        throw ShotError.render
      }
      let rect =
        horizontal
        ? CGRect(x: offset, y: 0, width: end - offset, height: out.h)
        : CGRect(x: 0, y: out.h - end, width: out.w, height: end - offset)
      out.context.draw(piece, in: rect)
      offset = end
    }
    return try out.image()
  }
}

enum PhotoDecoder {
  /// Decode a bounded, upright copy. Never rely on the EXIF orientation after editing.
  static func image(_ data: Data, maxSide: Int = 4096, maxPixels: Int = 12_000_000) throws
    -> CGImage
  {
    guard let s = CGImageSourceCreateWithData(data as CFData, nil),
      let p = CGImageSourceCopyPropertiesAtIndex(s, 0, nil) as? [CFString: Any],
      let w = p[kCGImagePropertyPixelWidth] as? Int, let h = p[kCGImagePropertyPixelHeight] as? Int,
      w > 0, h > 0
    else { throw ShotError.render }
    let ratio = min(1, sqrt(Double(maxPixels) / Double(w) / Double(h)))
    let side = max(1, Int(min(Double(maxSide), Double(max(w, h)) * ratio)))
    let options: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: side,
      kCGImageSourceShouldCacheImmediately: true,
    ]
    guard let image = CGImageSourceCreateThumbnailAtIndex(s, 0, options as CFDictionary) else {
      throw ShotError.render
    }
    return image
  }
}
