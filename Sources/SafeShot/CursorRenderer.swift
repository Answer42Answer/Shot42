import AppKit
import CoreImage
import Foundation

enum CursorStyle: String, CaseIterable, Identifiable, Equatable {
  case macosArrow
  case modernPointer
  case circleDot

  var id: String { rawValue }

  var title: String {
    switch self {
    case .macosArrow: return tr("经典", "Classic")
    case .modernPointer: return tr("现代", "Modern")
    case .circleDot: return tr("圆点", "Dot")
    }
  }
}

struct CursorSettings: Equatable {
  var enabled: Bool = true
  var scale: Double = 1.35
  var smoothing: Double = 0.55
  var autoHideIdle: Bool = true
  var style: CursorStyle = .macosArrow
  var showClicks: Bool = true
  var clickColor: RGBAColor = RGBAColor.solidPresets[4]
  var clickRadius: Double = 32.0
}

struct EvaluatedCursor {
  let x: Double
  let y: Double
  let kind: RecordedCursorKind
  let vx: Double
  let vy: Double
  let alpha: Double
  let pressScale: Double
}

/// Zero-phase trajectory smoother that smooths mouse jitter while anchoring
/// exact click coordinates so clicks never drift off UI targets.
final class CursorTrajectory: @unchecked Sendable {
  struct Node {
    var t: Double
    var x: Double
    var y: Double
    var kind: RecordedCursorKind
    var lastActiveT: Double
  }

  private let nodes: [Node]
  private let clicks: [ClickEvent]
  private let settings: CursorSettings

  init(events: RecordingEvents, settings: CursorSettings) {
    self.clicks = events.clicks.sorted { $0.t < $1.t }
    self.settings = settings
    let sorted = events.samples.sorted { $0.t < $1.t }
    guard !sorted.isEmpty else {
      self.nodes = []
      return
    }

    // 1. Gaussian temporal smoothing controlled by `settings.smoothing` (0...1)
    let sigma = settings.smoothing * 0.14
    var sx = [Double](repeating: 0, count: sorted.count)
    var sy = [Double](repeating: 0, count: sorted.count)

    if sigma < 0.004 || sorted.count < 3 {
      for i in sorted.indices {
        sx[i] = sorted[i].x
        sy[i] = sorted[i].y
      }
    } else {
      let window = sigma * 3.0
      let invTwoSigmaSq = 1.0 / (2.0 * sigma * sigma)
      for i in sorted.indices {
        let ti = sorted[i].t
        var wSum = 0.0
        var xSum = 0.0
        var ySum = 0.0
        var j = i
        while j >= 0 && ti - sorted[j].t <= window {
          let dt = ti - sorted[j].t
          let w = exp(-dt * dt * invTwoSigmaSq)
          wSum += w
          xSum += sorted[j].x * w
          ySum += sorted[j].y * w
          j -= 1
        }
        j = i + 1
        while j < sorted.count && sorted[j].t - ti <= window {
          let dt = sorted[j].t - ti
          let w = exp(-dt * dt * invTwoSigmaSq)
          wSum += w
          xSum += sorted[j].x * w
          ySum += sorted[j].y * w
          j += 1
        }
        sx[i] = wSum > 0 ? xSum / wSum : sorted[i].x
        sy[i] = wSum > 0 ? ySum / wSum : sorted[i].y
      }

      // 2. Click-anchoring: smoothly pull the trajectory back to exact click coordinates
      // scanning only within `span` around `nearestIdx` (O(C * K) instead of O(N * C)).
      let anchorSigma = max(0.035, sigma * 0.75)
      let invAnchor = 1.0 / (2.0 * anchorSigma * anchorSigma)
      let span = anchorSigma * 3.0
      for click in events.clicks {
        let nearestIdx = Self.nearestIndex(in: sorted, to: click.t)
        let dx = click.x - sx[nearestIdx]
        let dy = click.y - sy[nearestIdx]
        if abs(dx) < 1e-6 && abs(dy) < 1e-6 { continue }
        var j = nearestIdx
        while j >= 0 && click.t - sorted[j].t <= span {
          let dt = click.t - sorted[j].t
          let pull = exp(-dt * dt * invAnchor)
          sx[j] += dx * pull
          sy[j] += dy * pull
          j -= 1
        }
        j = nearestIdx + 1
        while j < sorted.count && sorted[j].t - click.t <= span {
          let dt = sorted[j].t - click.t
          let pull = exp(-dt * dt * invAnchor)
          sx[j] += dx * pull
          sy[j] += dy * pull
          j += 1
        }
      }
    }

    // 3. Track idle intervals for auto-hide using a two-pointer scan over sorted clicks (O(N + C))
    let sortedClicks = events.clicks.sorted { $0.t < $1.t }
    var clickPtr = 0
    var built = [Node]()
    built.reserveCapacity(sorted.count)
    var lastMoveT = sorted[0].t
    var lastMoveX = sx[0]
    var lastMoveY = sy[0]
    for i in sorted.indices {
      let t = sorted[i].t
      while clickPtr < sortedClicks.count && sortedClicks[clickPtr].t < t - 0.35 {
        clickPtr += 1
      }
      let dist = hypot(sx[i] - lastMoveX, sy[i] - lastMoveY)
      let nearClick =
        clickPtr < sortedClicks.count && abs(sortedClicks[clickPtr].t - t) < 0.35
      if dist > 0.0025 || nearClick {
        lastMoveT = t
        lastMoveX = sx[i]
        lastMoveY = sy[i]
      }
      built.append(Node(t: t, x: sx[i], y: sy[i], kind: sorted[i].kind, lastActiveT: lastMoveT))
    }
    self.nodes = built
  }

  private static func nearestIndex(in samples: [CursorSample], to t: Double) -> Int {
    var lo = 0
    var hi = samples.count - 1
    while lo < hi {
      let mid = (lo + hi) / 2
      if samples[mid].t < t { lo = mid + 1 } else { hi = mid }
    }
    if lo > 0 && abs(samples[lo - 1].t - t) < abs(samples[lo].t - t) { return lo - 1 }
    return lo
  }

  func evaluate(at sourceTime: Double) -> EvaluatedCursor? {
    guard !nodes.isEmpty else { return nil }
    var lo = 0
    var hi = nodes.count - 1
    while lo < hi {
      let mid = (lo + hi) / 2
      if nodes[mid].t < sourceTime { lo = mid + 1 } else { hi = mid }
    }
    let idx = lo
    let x: Double
    let y: Double
    let kind: RecordedCursorKind
    let lastActive: Double
    var vx = 0.0
    var vy = 0.0

    if idx == 0 {
      x = nodes[0].x
      y = nodes[0].y
      kind = nodes[0].kind
      lastActive = nodes[0].lastActiveT
    } else if sourceTime >= nodes[nodes.count - 1].t {
      let last = nodes[nodes.count - 1]
      x = last.x
      y = last.y
      kind = last.kind
      lastActive = last.lastActiveT
    } else {
      let a = nodes[idx - 1]
      let b = nodes[idx]
      let dt = max(1e-5, b.t - a.t)
      let f = min(1, max(0, (sourceTime - a.t) / dt))
      x = a.x + (b.x - a.x) * f
      y = a.y + (b.y - a.y) * f
      kind = f < 0.5 ? a.kind : b.kind
      lastActive = f < 0.5 ? a.lastActiveT : b.lastActiveT
      if dt < 0.25 {
        vx = (b.x - a.x) / dt
        vy = (b.y - a.y) / dt
      }
    }

    // Idle auto-hide fade
    var alpha = 1.0
    if settings.autoHideIdle {
      let idleFor = sourceTime - lastActive
      if idleFor > 1.6 {
        alpha = max(0.0, 1.0 - (idleFor - 1.6) / 0.35)
      }
    }

    // Press scale bounce during active click (binary search for first click near sourceTime)
    var pressScale = 1.0
    var cLo = 0
    var cHi = clicks.count
    while cLo < cHi {
      let mid = (cLo + cHi) / 2
      if clicks[mid].t <= sourceTime { cLo = mid + 1 } else { cHi = mid }
    }
    var ci = cLo - 1
    while ci >= 0 {
      let click = clicks[ci]
      if sourceTime - click.t > 1.2 { break }
      let end = click.releaseT ?? (click.t + 0.14)
      if sourceTime >= click.t && sourceTime <= end + 0.08 {
        if sourceTime <= end {
          pressScale = 0.82
        } else {
          let f = (sourceTime - end) / 0.08
          pressScale = 0.82 + 0.18 * f
        }
        break
      }
      ci -= 1
    }

    return EvaluatedCursor(
      x: x, y: y, kind: kind, vx: vx, vy: vy, alpha: alpha, pressScale: pressScale)
  }

  func activeRipples(at sourceTime: Double) -> [(x: Double, y: Double, progress: Double)] {
    guard settings.showClicks, !clicks.isEmpty else { return [] }
    let rippleDuration = 0.38
    var lo = 0
    var hi = clicks.count
    while lo < hi {
      let mid = (lo + hi) / 2
      if clicks[mid].t < sourceTime - rippleDuration { lo = mid + 1 } else { hi = mid }
    }
    var out = [(Double, Double, Double)]()
    var i = lo
    while i < clicks.count {
      let click = clicks[i]
      let dt = sourceTime - click.t
      if dt < 0 { break }
      if dt <= rippleDuration {
        out.append((click.x, click.y, dt / rippleDuration))
      }
      i += 1
    }
    return out
  }
}

/// GPU-friendly vector cursor & click ripple compositor.
final class CursorCompositor: @unchecked Sendable {
  let settings: CursorSettings
  let trajectory: CursorTrajectory
  private let spriteCache: [RecordedCursorKind: (image: CIImage, hotspot: CGPoint)]
  private let unitRipple: CIImage?

  init(events: RecordingEvents, settings: CursorSettings) {
    self.settings = settings
    self.trajectory = CursorTrajectory(events: events, settings: settings)
    var cache = [RecordedCursorKind: (CIImage, CGPoint)]()
    for kind in [RecordedCursorKind.arrow, .pointingHand, .iBeam, .crosshair] {
      cache[kind] = Self.makeSprite(style: settings.style, kind: kind)
    }
    self.spriteCache = cache
    self.unitRipple = Self.makeUnitRipple(color: settings.clickColor)
  }

  func composite(_ frame: CIImage, at sourceTime: Double) -> CIImage {
    guard settings.enabled else { return frame }
    let ext = frame.extent
    guard ext.width > 1, ext.height > 1 else { return frame }
    var out = frame

    // 1. Expanding click ripples (GPU-scaled cached ring, zero per-frame CGContext)
    let ripples = trajectory.activeRipples(at: sourceTime)
    let scaleRef = max(0.5, min(ext.width, ext.height) / 900.0)
    if let unitRipple, !ripples.isEmpty {
      for ripple in ripples {
        let eased = 1.0 - pow(1.0 - ripple.progress, 3.0)
        let radius = CGFloat(settings.clickRadius) * scaleRef * (0.35 + 1.15 * CGFloat(eased))
        let alpha = CGFloat(1.0 - ripple.progress) * 0.78
        if alpha > 0.02, radius >= 3 {
          let s = (radius * 2.0) / max(1, unitRipple.extent.width)
          let scaledRing = unitRipple
            .transformed(by: CGAffineTransform(scaleX: s, y: s))
            .applyingFilter(
              "CIColorMatrix",
              parameters: ["inputAVector": CIVector(x: 0, y: 0, z: 0, w: alpha)])
          let cx = ext.minX + CGFloat(ripple.x) * ext.width
          let cy = ext.minY + (1.0 - CGFloat(ripple.y)) * ext.height
          let tx = cx - scaledRing.extent.midX
          let ty = cy - scaledRing.extent.midY
          out = scaledRing.transformed(by: CGAffineTransform(translationX: tx, y: ty))
            .composited(over: out)
            .cropped(to: ext)
        }
      }
    }

    // 2. Cursor sprite
    guard let sample = trajectory.evaluate(at: sourceTime), sample.alpha > 0.01 else { return out }
    guard sample.x >= -0.05 && sample.x <= 1.05 && sample.y >= -0.05 && sample.y <= 1.05 else {
      return out
    }
    guard let sprite = spriteCache[sample.kind] ?? spriteCache[.arrow] else { return out }

    let totalScale = CGFloat(settings.scale * sample.pressScale) * scaleRef * 0.42
    let cx = ext.minX + CGFloat(sample.x) * ext.width
    let cy = ext.minY + (1.0 - CGFloat(sample.y)) * ext.height

    let scaled = sprite.image.transformed(by: CGAffineTransform(scaleX: totalScale, y: totalScale))
    let tx = cx - sprite.hotspot.x * totalScale
    let ty = cy - sprite.hotspot.y * totalScale
    var placed = scaled.transformed(by: CGAffineTransform(translationX: tx, y: ty))

    if sample.alpha < 0.99 {
      placed = placed.applyingFilter(
        "CIColorMatrix",
        parameters: ["inputAVector": CIVector(x: 0, y: 0, z: 0, w: CGFloat(sample.alpha))])
    }

    return placed.composited(over: out).cropped(to: ext)
  }

  private static func makeUnitRipple(color: RGBAColor) -> CIImage? {
    let dim = 160
    let radius: CGFloat = 68
    let cs = CGColorSpaceCreateDeviceRGB()
    guard
      let ctx = CGContext(
        data: nil, width: dim, height: dim, bitsPerComponent: 8, bytesPerRow: dim * 4,
        space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return nil }
    let center = CGPoint(x: CGFloat(dim) / 2, y: CGFloat(dim) / 2)
    ctx.setFillColor(CGColor(red: color.r, green: color.g, blue: color.b, alpha: 0.24))
    ctx.fillEllipse(
      in: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
    ctx.setStrokeColor(CGColor(red: color.r, green: color.g, blue: color.b, alpha: 1.0))
    ctx.setLineWidth(6.5)
    ctx.strokeEllipse(
      in: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
    guard let cg = ctx.makeImage() else { return nil }
    return CIImage(cgImage: cg)
  }

  /// Renders a crisp 128×128 HiDPI vector cursor sprite (Core Image bottom-left origin).
  private static func makeSprite(style: CursorStyle, kind: RecordedCursorKind) -> (CIImage, CGPoint) {
    let dim = 128
    let cs = CGColorSpaceCreateDeviceRGB()
    guard
      let ctx = CGContext(
        data: nil, width: dim, height: dim, bitsPerComponent: 8, bytesPerRow: dim * 4,
        space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else {
      return (CIImage.empty(), .zero)
    }

    ctx.setShadow(
      offset: CGSize(width: 0, height: -4), blur: 7,
      color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.35))

    let hotspot: CGPoint
    if style == .circleDot {
      let r: CGFloat = 20
      let rect = CGRect(x: 64 - r, y: 64 - r, width: r * 2, height: r * 2)
      ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.94))
      ctx.fillEllipse(in: rect)
      ctx.setShadow(offset: .zero, blur: 0, color: nil)
      ctx.setStrokeColor(CGColor(red: 0.1, green: 0.1, blue: 0.14, alpha: 0.92))
      ctx.setLineWidth(4.5)
      ctx.strokeEllipse(in: rect)
      hotspot = CGPoint(x: 64, y: 64)
    } else if kind == .iBeam {
      let path = CGMutablePath()
      path.move(to: CGPoint(x: 64, y: 30))
      path.addLine(to: CGPoint(x: 64, y: 98))
      path.move(to: CGPoint(x: 52, y: 30))
      path.addLine(to: CGPoint(x: 76, y: 30))
      path.move(to: CGPoint(x: 52, y: 98))
      path.addLine(to: CGPoint(x: 76, y: 98))
      ctx.setLineCap(.round)
      ctx.addPath(path)
      ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
      ctx.setLineWidth(9)
      ctx.strokePath()
      ctx.setShadow(offset: .zero, blur: 0, color: nil)
      ctx.addPath(path)
      ctx.setStrokeColor(CGColor(red: 0.08, green: 0.08, blue: 0.10, alpha: 1))
      ctx.setLineWidth(4.5)
      ctx.strokePath()
      hotspot = CGPoint(x: 64, y: 64)
    } else if kind == .pointingHand {
      // Crisp vector pointing hand (fingertip hotspot at (52, 102))
      let path = CGMutablePath()
      path.move(to: CGPoint(x: 46, y: 102))
      path.addQuadCurve(to: CGPoint(x: 58, y: 102), control: CGPoint(x: 52, y: 108))
      path.addLine(to: CGPoint(x: 58, y: 74))
      path.addLine(to: CGPoint(x: 68, y: 76))
      path.addQuadCurve(to: CGPoint(x: 78, y: 72), control: CGPoint(x: 76, y: 78))
      path.addLine(to: CGPoint(x: 86, y: 70))
      path.addQuadCurve(to: CGPoint(x: 94, y: 62), control: CGPoint(x: 94, y: 70))
      path.addLine(to: CGPoint(x: 94, y: 42))
      path.addQuadCurve(to: CGPoint(x: 76, y: 24), control: CGPoint(x: 94, y: 24))
      path.addLine(to: CGPoint(x: 46, y: 24))
      path.addQuadCurve(to: CGPoint(x: 28, y: 44), control: CGPoint(x: 32, y: 26))
      path.addLine(to: CGPoint(x: 22, y: 58))
      path.addQuadCurve(to: CGPoint(x: 34, y: 66), control: CGPoint(x: 22, y: 68))
      path.addLine(to: CGPoint(x: 46, y: 56))
      path.closeSubpath()

      ctx.setLineJoin(.round)
      ctx.addPath(path)
      ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
      ctx.fillPath()
      ctx.setShadow(offset: .zero, blur: 0, color: nil)
      ctx.addPath(path)
      ctx.setStrokeColor(CGColor(red: 0.08, green: 0.08, blue: 0.12, alpha: 1))
      ctx.setLineWidth(5.5)
      ctx.strokePath()
      hotspot = CGPoint(x: 52, y: 102)
    } else if kind == .crosshair {
      let path = CGMutablePath()
      path.move(to: CGPoint(x: 64, y: 30))
      path.addLine(to: CGPoint(x: 64, y: 98))
      path.move(to: CGPoint(x: 30, y: 64))
      path.addLine(to: CGPoint(x: 98, y: 64))
      ctx.setLineCap(.round)
      ctx.addPath(path)
      ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
      ctx.setLineWidth(8)
      ctx.strokePath()
      ctx.setShadow(offset: .zero, blur: 0, color: nil)
      ctx.addPath(path)
      ctx.setStrokeColor(CGColor(red: 0.08, green: 0.08, blue: 0.10, alpha: 1))
      ctx.setLineWidth(4)
      ctx.strokePath()
      hotspot = CGPoint(x: 64, y: 64)
    } else {
      // Classic macOS or Modern pointer arrow (tip at top-left in CG coords: (30, 102))
      let tip = CGPoint(x: 30, y: 102)
      let path = CGMutablePath()
      if style == .modernPointer {
        // Distinct sleek tailless modern pointer with rounded wedge & iris accent rim
        path.move(to: tip)
        path.addLine(to: CGPoint(x: 36, y: 34))
        path.addQuadCurve(to: CGPoint(x: 50, y: 38), control: CGPoint(x: 39, y: 27))
        path.addLine(to: CGPoint(x: 62, y: 56))
        path.addLine(to: CGPoint(x: 84, y: 62))
        path.addQuadCurve(to: CGPoint(x: 86, y: 76), control: CGPoint(x: 94, y: 66))
        path.closeSubpath()
      } else {
        path.move(to: tip)
        path.addLine(to: CGPoint(x: 30, y: 28))
        path.addLine(to: CGPoint(x: 48, y: 46))
        path.addLine(to: CGPoint(x: 62, y: 18))
        path.addLine(to: CGPoint(x: 73, y: 24))
        path.addLine(to: CGPoint(x: 59, y: 52))
        path.addLine(to: CGPoint(x: 84, y: 52))
        path.closeSubpath()
      }
      ctx.setLineJoin(.round)
      ctx.addPath(path)
      ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
      ctx.setLineWidth(7.5)
      ctx.strokePath()
      ctx.setShadow(offset: .zero, blur: 0, color: nil)
      ctx.addPath(path)
      ctx.setFillColor(
        style == .modernPointer
          ? CGColor(red: 0.12, green: 0.13, blue: 0.18, alpha: 1)
          : CGColor(red: 0.05, green: 0.05, blue: 0.06, alpha: 1))
      ctx.fillPath()
      hotspot = tip
    }

    guard let cg = ctx.makeImage() else { return (CIImage.empty(), .zero) }
    return (CIImage(cgImage: cg), hotspot)
  }
}
