import CoreGraphics
import CoreVideo
import Pixels

// A window drag translates sharp UI pixels, often too far between frames for
// optical flow. Locate the original patch in the actual encoded coordinate space.
struct WindowMotion {
  enum Match {
    case found(CGRect)
    case ambiguous, missing
  }
  private let reference: [Int]
  private let deviation: Int
  let variation: Int
  private let probes: [SSProbe]
  private let width, height, patchWidth, patchHeight: Int
  private let box: CGRect
  private let origin: CGPoint

  // Sample the same number of pixels after any integer translation. The privacy
  // mask uses a separate outward-rounded rectangle with a safety margin.
  static func sampleRect(_ box: CGRect, size: CGSize) -> CGRect {
    let rect = CGRect(
      x: (box.minX * size.width).rounded(), y: (box.minY * size.height).rounded(),
      width: max(1, (box.width * size.width).rounded()),
      height: max(1, (box.height * size.height).rounded()))
    return rect.intersection(CGRect(origin: .zero, size: size))
  }

  init?(image: CGImage, box: CGRect) {
    let r = Self.sampleRect(box, size: CGSize(width: image.width, height: image.height))
    guard !r.isEmpty, let crop = image.cropping(to: r),
      let patch = try? Raster(crop)
    else { return nil }
    reference = Self.signature(patch.bytes, stride: patch.w * 4, w: patch.w, h: patch.h)
    let average = reference.reduce(0, +) / reference.count
    deviation = reference.reduce(0) { $0 + abs($1 - average) }
    variation = (reference.max() ?? 0) - (reference.min() ?? 0)
    width = image.width
    height = image.height
    patchWidth = patch.w
    patchHeight = patch.h
    origin = r.origin
    self.box = box
    // One regular and one high-contrast probe per cell. This gives small
    // characters on otherwise white backgrounds a vote in the search.
    func sample(_ x: Int, _ y: Int) -> SSProbe {
      let p = patch.bytes + 4 * (y * patch.w + x)
      return SSProbe(x: Int32(x), y: Int32(y), r: p[0], g: p[1], b: p[2])
    }
    func luminance(_ p: SSProbe) -> Int { (Int(p.r) + 2 * Int(p.g) + Int(p.b)) / 4 }
    let cols = min(16, patch.w)
    let rows = min(8, patch.h)
    var regular = [SSProbe]()
    for j in 0..<rows {
      for i in 0..<cols {
        regular.append(
          sample((2 * i + 1) * patch.w / (2 * cols), (2 * j + 1) * patch.h / (2 * rows)))
      }
    }
    let mean = regular.reduce(0) { $0 + luminance($1) } / regular.count
    func contrast(_ p: SSProbe) -> Int { abs(luminance(p) - mean) }
    var detail = [SSProbe]()
    for j in 0..<rows {
      for i in 0..<cols {
        var pick = regular[j * cols + i]
        for v in 0..<4 {
          for u in 0..<4 {
            let p = sample(
              (i * 8 + u * 2 + 1) * patch.w / (8 * cols),
              (j * 8 + v * 2 + 1) * patch.h / (8 * rows))
            if contrast(p) > contrast(pick) { pick = p }
          }
        }
        detail.append(pick)
      }
    }
    detail.sort { contrast($0) > contrast($1) }
    regular.sort { contrast($0) < contrast($1) }
    probes = zip(detail, regular).flatMap { [$0, $1] }
  }

  // Sample relative to the patch. GPU mipmaps use a frame-relative grid, which
  // can give identical text different signatures as its window crosses pixels.
  // RGBA and BGRA share the same green channel and equal red/blue weights.
  private static func signature(_ data: UnsafePointer<UInt8>, stride: Int, w: Int, h: Int) -> [Int]
  {
    var values = [Int](repeating: 0, count: 24 * 16)
    for j in 0..<64 {
      let row = data + ((2 * j + 1) * h / 128) * stride
      for i in 0..<96 {
        let p = row + ((2 * i + 1) * w / 192) * 4
        values[(j / 4) * 24 + (i / 4)] += Int(p[0]) + 2 * Int(p[1]) + Int(p[2])
      }
    }
    return values.map { $0 / 64 }
  }

  func matches(_ buffer: CVPixelBuffer, _ box: CGRect, precise: Bool) -> Bool {
    guard FilmMask(rect: box).valid, let values = signature(in: buffer, at: box) else {
      return false
    }
    let difference = zip(reference, values).reduce(0) { $0 + abs($1.0 - $1.1) }
    // Keep flat areas from matching a mostly white field after the text has gone.
    let variation = (values.max() ?? 0) - (values.min() ?? 0)
    guard variation >= 20 else { return false }
    if precise { return difference <= min(reference.count * 6, deviation / 4) }
    return difference <= min(reference.count * 32, max(reference.count * 4, deviation))
  }

  private func signature(in buffer: CVPixelBuffer, at box: CGRect) -> [Int]? {
    guard CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_32BGRA,
      CVPixelBufferGetWidth(buffer) == width, CVPixelBufferGetHeight(buffer) == height,
      CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess
    else { return nil }
    defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
    let r = Self.sampleRect(box, size: CGSize(width: width, height: height))
    guard !r.isEmpty,
      let bytes = CVPixelBufferGetBaseAddress(buffer)?.assumingMemoryBound(to: UInt8.self)
    else { return nil }
    let stride = CVPixelBufferGetBytesPerRow(buffer)
    return Self.signature(
      bytes + Int(r.minY) * stride + Int(r.minX) * 4,
      stride: stride, w: Int(r.width), h: Int(r.height))
  }

  func locate(in buffer: CVPixelBuffer, near previous: CGRect, recovering: Bool) -> Match {
    guard CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_32BGRA,
      CVPixelBufferGetWidth(buffer) == width, CVPixelBufferGetHeight(buffer) == height,
      let stride = Int32(exactly: CVPixelBufferGetBytesPerRow(buffer)),
      CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess
    else { return .missing }
    defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
    guard let bytes = CVPixelBufferGetBaseAddress(buffer)?.assumingMemoryBound(to: UInt8.self)
    else { return .missing }
    var x: Int32 = 0
    var y: Int32 = 0
    func search(_ left: Int, _ top: Int, _ right: Int, _ bottom: Int) -> Int32 {
      ss_locate(
        bytes, Int32(width), Int32(height), stride, probes, Int32(probes.count),
        Int32(patchWidth), Int32(patchHeight), Int32(left), Int32(top), Int32(right), Int32(bottom),
        &x, &y)
    }
    let cx = Int(previous.midX * CGFloat(width)) - patchWidth / 2
    let cy = Int(previous.midY * CGFloat(height)) - patchHeight / 2
    var result = recovering ? 0 : search(cx - 96, cy - 96, cx + 96, cy + 96)
    if result == 0 { result = search(0, 0, width, height) }
    guard result > 0 else { return result < 0 ? .ambiguous : .missing }
    let translated = box.offsetBy(
      dx: (CGFloat(x) - origin.x) / CGFloat(width),
      dy: (CGFloat(y) - origin.y) / CGFloat(height))
    return .found(translated.intersection(FilmMask.unit))
  }

  func locateLocal(in buffer: CVPixelBuffer, expected: CGRect, radius: Int = 8) -> Match {
    guard CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_32BGRA,
      CVPixelBufferGetWidth(buffer) == width, CVPixelBufferGetHeight(buffer) == height,
      let stride = Int32(exactly: CVPixelBufferGetBytesPerRow(buffer)),
      CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess
    else { return .missing }
    defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
    guard let bytes = CVPixelBufferGetBaseAddress(buffer)?.assumingMemoryBound(to: UInt8.self)
    else { return .missing }
    var x: Int32 = 0
    var y: Int32 = 0
    let left = Int(expected.minX * CGFloat(width)) - radius
    let top = Int(expected.minY * CGFloat(height)) - radius
    let right = left + radius * 2
    let bottom = top + radius * 2
    let result = ss_locate(
      bytes, Int32(width), Int32(height), stride, probes, Int32(probes.count),
      Int32(patchWidth), Int32(patchHeight), Int32(left), Int32(top), Int32(right), Int32(bottom),
      &x, &y)
    guard result > 0 else { return result < 0 ? .ambiguous : .missing }
    let translated = box.offsetBy(
      dx: (CGFloat(x) - origin.x) / CGFloat(width),
      dy: (CGFloat(y) - origin.y) / CGFloat(height))
    return .found(translated.intersection(FilmMask.unit))
  }
}

// Editing has a second chance to verify a partially occluded target. A cursor
// or caret can invalidate the complete patch while two separated details still
// identify the same translation. Never extrapolate through a failed match.
final class EditTracker {
  private let primary: FilmTracker
  private let box: CGRect
  private let size: CGSize
  private let details: [(rect: CGRect, patch: WindowMotion)]
  private var lastLostFingerprint: [UInt8]?

  init(box: CGRect, image: CGImage) throws {
    primary = try FilmTracker(box: box, referenceImage: image)
    self.box = box
    size = CGSize(width: image.width, height: image.height)
    let horizontal = box.width * size.width >= box.height * size.height
    var parts = [(CGRect, WindowMotion)]()
    for i in 0..<3 {
      var rect = box
      if horizontal {
        rect.size.width /= 3
        rect.origin.x += CGFloat(i) * rect.width
      } else {
        rect.size.height /= 3
        rect.origin.y += CGFloat(i) * rect.height
      }
      guard rect.width * size.width >= 10, rect.height * size.height >= 10,
        let patch = WindowMotion(image: image, box: rect),
        patch.variation >= 32
      else { continue }
      parts.append((rect, patch))
    }
    details = parts
  }

  private static func frameFingerprint(_ buffer: CVPixelBuffer) -> [UInt8]? {
    guard CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_32BGRA,
      CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess
    else { return nil }
    defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
    guard let base = CVPixelBufferGetBaseAddress(buffer)?.assumingMemoryBound(to: UInt8.self)
    else { return nil }
    let w = CVPixelBufferGetWidth(buffer)
    let h = CVPixelBufferGetHeight(buffer)
    let stride = CVPixelBufferGetBytesPerRow(buffer)
    let cols = 16
    let rows = 12
    var sig = [UInt8]()
    sig.reserveCapacity(cols * rows * 3)
    for r in 0..<rows {
      let y = (r * h + h / 2) / rows
      let rowPtr = base + y * stride
      for c in 0..<cols {
        let x = (c * w + w / 2) / cols
        let px = rowPtr + x * 4
        sig.append(px[0])
        sig.append(px[1])
        sig.append(px[2])
      }
    }
    return sig
  }

  func next(_ buffer: CVPixelBuffer, afterCut: Bool) -> CGRect? {
    if let match = primary.next(buffer, afterCut: afterCut) {
      lastLostFingerprint = nil
      return match
    }
    guard !primary.ambiguous, details.count >= 2 else { return nil }
    // Skip redundant full-frame recovery scans when the frame is completely static while lost.
    let fp = Self.frameFingerprint(buffer)
    if let fp, let prev = lastLostFingerprint, fp == prev {
      return nil
    }
    var votes = [CGPoint]()
    var firstShift: CGPoint?
    for (i, detail) in details.enumerated() {
      if votes.count + details.count - i < 2 { break }
      let (rect, patch) = detail
      let matchResult: WindowMotion.Match
      if let shift = firstShift {
        // Verify subsequent details locally around the first candidate shift instead of full-frame scans.
        let expected = rect.offsetBy(dx: shift.x, dy: shift.y)
        matchResult = patch.locateLocal(in: buffer, expected: expected, radius: 8)
      } else {
        matchResult = patch.locate(in: buffer, near: rect, recovering: true)
      }
      guard case .found(let found) = matchResult,
        patch.matches(buffer, found, precise: true)
      else { continue }
      let shift = CGPoint(x: found.minX - rect.minX, y: found.minY - rect.minY)
      if let first = votes.first,
        abs(first.x - shift.x) * size.width > 2 || abs(first.y - shift.y) * size.height > 2
      {
        lastLostFingerprint = fp
        return nil
      }
      if firstShift == nil { firstShift = shift }
      votes.append(shift)
    }
    guard votes.count >= 2, let delta = votes.first else {
      lastLostFingerprint = fp
      return nil
    }
    lastLostFingerprint = nil
    return box.offsetBy(dx: delta.x, dy: delta.y)
      .insetBy(dx: -box.width * 0.12, dy: -box.height * 0.15).intersection(FilmMask.unit)
  }
}
