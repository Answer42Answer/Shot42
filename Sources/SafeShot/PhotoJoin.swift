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

/// Compact row fingerprints shortlist plausible neighbours. The final decision
/// uses the actual overlapping band. A repeated header alone is never a link.
private struct PageSample {
  let raster: Raster
  let width: Int
  let rows: [UInt64: Int]
  init(_ image: CGImage) throws {
    width = image.width
    let s = try Raster(min(image.width, 112), image.height)
    s.context.interpolationQuality = .low
    s.context.draw(image, in: CGRect(x: 0, y: 0, width: s.w, height: s.h))
    raster = s
    var result = [UInt64: Int]()
    for y in 0..<s.h {
      let row = s.bytes + y * s.w * 4
      var hash: UInt64 = 5381
      var lo = 255
      var hi = 0
      for x in stride(from: s.w / 12, to: s.w - s.w / 12, by: max(1, s.w / 42)) {
        let px = row + x * 4
        let l = (Int(px[0]) + 2 * Int(px[1]) + Int(px[2])) >> 2
        lo = min(lo, l)
        hi = max(hi, l)
        hash = (hash &* 33) ^ UInt64(l >> 4)
      }
      guard hi - lo >= 16 else { continue }
      result[hash] = result[hash] == nil ? y : -1
    }
    rows = result.filter { $0.value >= 0 }
  }

  func votes(to next: Self) -> (delta: Int, count: Int) {
    guard width == next.width else { return (0, 0) }
    var votes = [Int: Int]()
    for (hash, y) in rows {
      if let b = next.rows[hash], y > b { votes[y - b, default: 0] += 1 }
    }
    let best = votes.max { $0.value == $1.value ? $0.key > $1.key : $0.value < $1.value }
    return (best?.key ?? 0, best?.value ?? 0)
  }

  /// Short overlaps and different screenshot heights may not meet the live
  /// scroll matcher's frame-size constraint. Verify a unique, contiguous band
  /// of pixel-identical content around multiple high-information rows.
  func exactBand(to next: Self, delta: Int) -> JoinSeam? {
    guard delta > 0, width == next.width, raster.w >= 32 else { return nil }
    let h = min(next.raster.h, raster.h - delta)
    guard h >= 24 else { return nil }
    let anchors = Set(
      rows.compactMap { k, y -> Int? in
        guard y >= delta, next.rows[k] == y - delta else { return nil }
        return y - delta
      })
    guard anchors.count >= 5 else { return nil }
    var start = 0
    var count = 0
    var first = 0
    var last = 0
    var winner = 0
    var center = 0
    let w = raster.w
    let margin = max(1, w / 16)
    for y in 0...h {
      let equal =
        y < h
        && memcmp(
          raster.bytes + 4 * ((y + delta) * w + margin), next.raster.bytes + 4 * (y * w + margin),
          (w - 2 * margin) * 4) == 0
      if equal {
        if anchors.contains(y) {
          if count == 0 { first = y }
          count += 1
          last = y
        }
      } else {
        if count > winner && last - first >= 12 && y - start >= 24 {
          winner = count
          center = (first + last) / 2
        }
        count = 0
        start = y + 1
      }
    }
    guard winner >= 5 else { return nil }
    return JoinSeam(tail: raster.h - center - delta, head: center, verified: true)
  }
}

struct PhotoJoin {
  let input: [CGImage]
  let mode: JoinMode
  private(set) var order: [Int]
  var images: [CGImage] { order.map { input[$0] } }
  var seams: [JoinSeam]
  private var matches: [Int: JoinSeam] = [:]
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
    let samples = try images.map { image in
      try Task.checkCancellation()
      return try PageSample(image)
    }
    struct Link {
      let a: Int
      let b: Int
      let distance: Int
      let exact: Bool
    }
    var links = [Link]()
    for a in images.indices {
      try Task.checkCancellation()
      for b in images.indices where a != b && images[a].width == images[b].width {
        let vote = samples[a].votes(to: samples[b])
        let near = abs(a - b) == 1
        // Exact anchors cover shuffled sets efficiently. Allow approximate
        // matches on neighbours and small batches (e.g. recompressed images).
        guard vote.count >= 4 || near || images.count <= 6 else { continue }
        var seam = samples[a].exactBand(to: samples[b], delta: vote.delta) ?? JoinSeam()
        let exact = seam.verified
        if !exact {
          seam = JoinSeam.match(samples[a].raster, samples[b].raster)
        }
        guard seam.verified else { continue }
        let d = images[a].height - seam.head - seam.tail
        guard d > 0 else { continue }
        matches[pair(a, b)] = seam
        links.append(Link(a: a, b: b, distance: d, exact: exact))
      }
    }
    // Join nearest fragments first. Each image can have at most one
    // predecessor and successor. Cycles never merge distinct chains.
    // An approximate reverse match on patterned backgrounds must never
    // outrank a verified exact band in the forward direction.
    for link in links where link.exact {
      if !links.contains(where: { $0.a == link.b && $0.b == link.a && $0.exact }) {
        matches.removeValue(forKey: pair(link.b, link.a))
      }
    }
    links.removeAll { matches[pair($0.a, $0.b)] == nil }
    links.sort { ($0.distance, $0.a, $0.b) < ($1.distance, $1.a, $1.b) }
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
      let proposed = kept[key] ?? matches[key] ?? JoinSeam(verified: mode != .scroll)
      seams[i] = JoinSeam()
      if proposed.tail < axisLength(i) - head(i) && proposed.head < axisLength(i + 1) {
        seams[i] = proposed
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
