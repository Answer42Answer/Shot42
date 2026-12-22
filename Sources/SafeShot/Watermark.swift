import SwiftUI
import os

#if os(iOS)
  import UIKit
#else
  import AppKit
#endif

struct Watermark: Codable, Equatable {
  var enabled = false
  var text = "答案42"
  var logo: Data?
  var usesLogo = false
  var style = 0
  var color = 0
  var opacity = 0.65
  var fraction = 0.21
  #if os(iOS)
    var tiled = true
  #else
    var tiled = false
  #endif
  var angle = -25.0
  var spacing = 0.65
  var x = 1.0
  var y = 1.0
  var valid: Bool {
    usesLogo ? logo != nil : !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

  static let colors: [ShotColor] = [
    .white, .black, .systemRed, .systemBlue, .systemOrange, .systemPurple,
  ]
  private var font: ShotFont {
    switch style {
    case 1: return .monospacedSystemFont(ofSize: 64, weight: .medium)
    case 2: return ShotFont(name: "Georgia-Bold", size: 64) ?? .boldSystemFont(ofSize: 64)
    default: return .systemFont(ofSize: 64, weight: .semibold)
    }
  }
  private struct LogoCacheEntry: @unchecked Sendable {
    let count: Int
    let prefixHash: Int
    let image: CGImage
  }
  private static let logoCache = OSAllocatedUnfairLock<LogoCacheEntry?>(initialState: nil)
  private static let currentCache = OSAllocatedUnfairLock<Watermark?>(initialState: nil)

  private static func cachedLogoImage(from data: Data) throws -> CGImage {
    let count = data.count
    let hash = data.prefix(128).hashValue ^ data.suffix(128).hashValue
    if let hit = logoCache.withLock({ $0 }), hit.count == count, hit.prefixHash == hash {
      return hit.image
    }
    let decoded = try PhotoDecoder.image(data, maxSide: 1024)
    logoCache.withLock { $0 = LogoCacheEntry(count: count, prefixHash: hash, image: decoded) }
    return decoded
  }

  /// Draw in a top-left coordinate system after the image has been flattened.
  func draw(in c: CGContext, bounds r: CGRect) throws {
    guard enabled else { return }
    guard valid, !r.isEmpty, Self.colors.indices.contains(color) else { throw ShotError.render }
    let logoImage = try usesLogo ? logo.map { try Self.cachedLogoImage(from: $0) } : nil
    let attributes: [NSAttributedString.Key: Any] = [
      .font: font, .foregroundColor: Self.colors[color],
    ]
    let size =
      logoImage.map { CGSize(width: $0.width, height: $0.height) }
      ?? (text as NSString).size(withAttributes: attributes)
    guard size.width > 0, size.height > 0 else { throw ShotError.render }
    let base = min(r.width, r.height)
    let width = base * max(0.06, min(tiled ? 0.32 : 0.85, fraction))
    let ratio = min(width / size.width, base * (tiled ? 0.32 : 0.55) / size.height)
    let w = size.width * ratio
    let h = size.height * ratio
    c.saveGState()
    defer { c.restoreGState() }
    c.clip(to: r)
    c.setAlpha(max(0.05, min(1, opacity)))
    #if os(iOS)
      UIGraphicsPushContext(c)
      defer { UIGraphicsPopContext() }
    #else
      NSGraphicsContext.saveGraphicsState()
      NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: true)
      defer { NSGraphicsContext.restoreGraphicsState() }
    #endif
    func stamp(_ cx: CGFloat, _ cy: CGFloat) {
      c.saveGState()
      c.translateBy(x: cx, y: cy)
      c.scaleBy(x: ratio, y: ratio)
      let box = CGRect(
        x: -size.width / 2, y: -size.height / 2, width: size.width, height: size.height)
      if let logoImage {
        c.scaleBy(x: 1, y: -1)
        c.draw(logoImage, in: box)
      } else {
        c.setShadow(
          offset: CGSize(width: 0, height: 1), blur: 3,
          color: ShotColor.black.withAlphaComponent(0.55).cgColor)
        (text as NSString).draw(at: box.origin, withAttributes: attributes)
      }
      c.restoreGState()
    }
    if tiled {
      // Rotate the lattice as a whole. Include partial tiles beyond all four
      // edges, including for crops whose origin isn't the image origin.
      let visible = c.boundingBoxOfClipPath.intersection(r)
      guard !visible.isEmpty else { return }
      let theta = angle * .pi / 180
      let gap = max(w, h) * min(2, max(0, spacing)) * 0.55
      let minimum = min(base / 3, max(base / 18, sqrt(r.width * r.height / 4000)))
      let step = min(base * 0.44, max(minimum, w + gap))
      let row = min(base * 0.44, max(minimum, h + gap))
      c.translateBy(x: r.midX, y: r.midY)
      c.rotate(by: theta)
      let clip = visible.offsetBy(dx: -r.midX, dy: -r.midY)
        .insetBy(dx: -hypot(w, h) / 2, dy: -hypot(w, h) / 2)
      let limits = clip.applying(CGAffineTransform(rotationAngle: -theta))
      let cosA = cos(theta)
      let sinA = sin(theta)
      for i in Int(floor(limits.minY / row))...Int(ceil(limits.maxY / row)) {
        let y = CGFloat(i) * row
        var lo = limits.minX
        var hi = limits.maxX
        // Bound each row separately. A diagonal strip on a very tall
        // screenshot must not visit the entire enclosing square.
        if abs(cosA) > 0.00001 {
          let a = (clip.minX + y * sinA) / cosA
          let b = (clip.maxX + y * sinA) / cosA
          lo = max(lo, min(a, b))
          hi = min(hi, max(a, b))
        }
        if abs(sinA) > 0.00001 {
          let a = (clip.minY - y * cosA) / sinA
          let b = (clip.maxY - y * cosA) / sinA
          lo = max(lo, min(a, b))
          hi = min(hi, max(a, b))
        }
        guard lo <= hi else { continue }
        for j in Int(floor(lo / step))...Int(ceil(hi / step)) { stamp(CGFloat(j) * step, y) }
      }
    } else {
      let margin = base * 0.035
      stamp(
        r.minX + margin + w / 2 + (r.width - w - 2 * margin) * min(1, max(0, x)),
        r.minY + margin + h / 2 + (r.height - h - 2 * margin) * min(1, max(0, y)))
    }
  }
  func apply(_ image: CGImage) throws -> CGImage {
    guard enabled else { return image }
    let out = try Raster(image)
    let c = out.context
    c.translateBy(x: 0, y: CGFloat(out.h))
    c.scaleBy(x: 1, y: -1)
    try draw(in: c, bounds: CGRect(x: 0, y: 0, width: out.w, height: out.h))
    return try out.image()
  }

  struct Preset: Codable, Identifiable {
    let id: UUID
    var name: String
    var value: Watermark
  }
  static var current: Self {
    if let cached = currentCache.withLock({ $0 }) { return cached }
    let loaded = load("default", fallback: Self())
    currentCache.withLock { $0 = loaded }
    return loaded
  }
  static var presets: [Preset] { load("presets", fallback: [Preset]()) }
  private static func file(_ name: String) throws -> URL {
    let fm = FileManager.default
    let root = try fm.url(
      for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
    let dir = root.appendingPathComponent("Shot42/Watermarks", isDirectory: true)
    try fm.createDirectory(
      at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    return dir.appendingPathComponent(name + ".plist")
  }
  private static func load<T: Decodable>(_ name: String, fallback: T) -> T {
    (try? PropertyListDecoder().decode(T.self, from: Data(contentsOf: file(name)))) ?? fallback
  }
  static func store<T: Encodable>(_ value: T, as name: String) throws {
    try PropertyListEncoder().encode(value).write(to: file(name), options: .atomic)
    if name == "default", let wm = value as? Watermark {
      currentCache.withLock { $0 = wm }
    }
  }
}
