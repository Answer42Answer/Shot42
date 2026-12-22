import CoreImage
import Foundation

enum ZoomMode: Equatable {
  case followCursor
  /// Fixed normalized top-left target `(x, y)` in `[0, 1] x [0, 1]`.
  case manual(x: Double, y: Double)
}

struct ZoomSegment: Identifiable, Equatable {
  var id: UUID = UUID()
  /// Output-timeline start and end in seconds.
  var start: Double
  var end: Double
  /// Magnification factor (`1.25 ... 3.5`).
  var scale: Double = 1.8
  var mode: ZoomMode = .followCursor

  var duration: Double { max(0, end - start) }
}

struct SmartZoomState: Equatable {
  let scale: Double
  /// Normalized top-left camera center in `[0, 1]`.
  let centerX: Double
  let centerY: Double
  /// Approximate instantaneous camera pan velocity (normalized screen units / sec).
  let velocityX: Double
  let velocityY: Double

  static let identity = SmartZoomState(scale: 1.0, centerX: 0.5, centerY: 0.5, velocityX: 0, velocityY: 0)
}

final class SmartZoomEvaluator: @unchecked Sendable {
  let segments: [ZoomSegment]
  private let edits: FilmEdits
  private let trajectory: CursorTrajectory?

  init(segments: [ZoomSegment], edits: FilmEdits, trajectory: CursorTrajectory?) {
    self.segments = segments.sorted { $0.start < $1.start }
    self.edits = edits
    self.trajectory = trajectory
  }

  private static func smoothstep(_ t: Double) -> Double {
    let x = min(1.0, max(0.0, t))
    return x * x * (3.0 - 2.0 * x)
  }

  private static func cubicEaseOut(_ t: Double) -> Double {
    let x = min(1.0, max(0.0, t))
    let inv = 1.0 - x
    return 1.0 - inv * inv * inv
  }

  func state(at outputTime: Double) -> SmartZoomState {
    let base = rawState(at: outputTime)
    guard base.scale > 1.001 else { return base }
    let dt = 1.0 / 60.0
    let prev = rawState(at: max(0, outputTime - dt))
    let vx = (base.centerX - prev.centerX) / dt
    let vy = (base.centerY - prev.centerY) / dt
    return SmartZoomState(
      scale: base.scale, centerX: base.centerX, centerY: base.centerY, velocityX: vx, velocityY: vy)
  }

  private func findSegment(at outputTime: Double) -> ZoomSegment? {
    var lo = 0
    var hi = segments.count
    while lo < hi {
      let mid = (lo + hi) / 2
      if segments[mid].start <= outputTime {
        lo = mid + 1
      } else {
        hi = mid
      }
    }
    guard lo > 0 else { return nil }
    let seg = segments[lo - 1]
    return outputTime <= seg.end ? seg : nil
  }

  private func rawState(at outputTime: Double) -> SmartZoomState {
    guard let seg = findSegment(at: outputTime), seg.duration > 0.05 else {
      return .identity
    }

    let easeIn = min(0.32, seg.duration * 0.35)
    let easeOut = min(0.38, seg.duration * 0.35)
    let weight: Double
    if outputTime - seg.start < easeIn {
      weight = Self.cubicEaseOut((outputTime - seg.start) / max(0.01, easeIn))
    } else if seg.end - outputTime < easeOut {
      weight = Self.smoothstep((seg.end - outputTime) / max(0.01, easeOut))
    } else {
      weight = 1.0
    }

    let targetScale = min(3.5, max(1.05, seg.scale))
    let scale = 1.0 + (targetScale - 1.0) * weight
    guard scale > 1.001 else { return .identity }

    let rawTarget: (Double, Double)
    switch seg.mode {
    case .manual(let mx, let my):
      rawTarget = (mx, my)
    case .followCursor:
      if let trajectory {
        // Low-pass average + soft deadzone around segment anchor so micro-jitters
        // don't shake the zoomed camera while deliberate moves pan smoothly.
        let srcT = edits.sourceTime(outputTime)
        let anchorSrcT = edits.sourceTime(seg.start + min(0.35, seg.duration * 0.5))
        let anchor = trajectory.evaluate(at: anchorSrcT)
        let offsets = [-0.16, -0.08, 0.0, 0.08, 0.16]
        var sumX = 0.0
        var sumY = 0.0
        var count = 0.0
        for off in offsets {
          if let sample = trajectory.evaluate(at: max(0, srcT + off)) {
            sumX += sample.x
            sumY += sample.y
            count += 1
          }
        }
        if count > 0 {
          let avgX = sumX / count
          let avgY = sumY / count
          if let anchor {
            let deadzone = 0.045
            let dx = avgX - anchor.x
            let dy = avgY - anchor.y
            let dist = hypot(dx, dy)
            if dist <= deadzone {
              rawTarget = (anchor.x, anchor.y)
            } else {
              let pull = (dist - deadzone) / dist
              rawTarget = (anchor.x + dx * pull, anchor.y + dy * pull)
            }
          } else {
            rawTarget = (avgX, avgY)
          }
        } else {
          rawTarget = (0.5, 0.5)
        }
      } else {
        rawTarget = (0.5, 0.5)
      }
    }

    // Lerp camera center from 0.5 toward target by ease weight, then strictly clamp to edges
    let blendedX = 0.5 + (rawTarget.0 - 0.5) * weight
    let blendedY = 0.5 + (rawTarget.1 - 0.5) * weight
    let halfW = 0.5 / scale
    let halfH = 0.5 / scale
    let clampedX = min(1.0 - halfW, max(halfW, blendedX))
    let clampedY = min(1.0 - halfH, max(halfH, blendedY))
    return SmartZoomState(scale: scale, centerX: clampedX, centerY: clampedY, velocityX: 0, velocityY: 0)
  }

  /// Normalized top-left viewport rectangle `[0, 1] x [0, 1]` currently visible at `outputTime`.
  func currentViewport(at outputTime: Double) -> CGRect {
    let st = rawState(at: outputTime)
    guard st.scale > 1.001 else { return CGRect(x: 0, y: 0, width: 1, height: 1) }
    let w = 1.0 / st.scale
    let h = 1.0 / st.scale
    let minX = max(0, min(1.0 - w, st.centerX - w / 2))
    let minY = max(0, min(1.0 - h, st.centerY - h / 2))
    return CGRect(x: minX, y: minY, width: w, height: h)
  }

  /// Crops and scales `image` around the evaluated zoom viewport, returning the
  /// transformed frame (same extent) plus camera state for downstream motion blur.
  func apply(to image: CIImage, at outputTime: Double) -> (CIImage, SmartZoomState) {
    let st = state(at: outputTime)
    guard st.scale > 1.001 else { return (image, st) }
    let ext = image.extent
    guard ext.width > 1, ext.height > 1 else { return (image, st) }

    let cropW = ext.width / CGFloat(st.scale)
    let cropH = ext.height / CGFloat(st.scale)
    // Convert top-left centerY into Core Image bottom-left Y
    let ciCenterX = ext.minX + CGFloat(st.centerX) * ext.width
    let ciCenterY = ext.minY + (1.0 - CGFloat(st.centerY)) * ext.height

    let minX = max(ext.minX, min(ext.maxX - cropW, ciCenterX - cropW / 2))
    let minY = max(ext.minY, min(ext.maxY - cropH, ciCenterY - cropH / 2))
    let cropRect = CGRect(x: minX, y: minY, width: cropW, height: cropH)

    let cropped = image.cropped(to: cropRect)
    let sx = ext.width / cropRect.width
    let sy = ext.height / cropRect.height
    let tx = ext.minX - cropRect.minX * sx
    let ty = ext.minY - cropRect.minY * sy
    let zoomed = cropped
      .transformed(by: CGAffineTransform(a: sx, b: 0, c: 0, d: sy, tx: tx, ty: ty))
      .cropped(to: ext)
    return (zoomed, st)
  }

  /// Maps click clusters from source-clock `RecordingEvents` onto output timeline
  /// `ZoomSegment`s (respecting cuts and speed changes).
  static func autoGenerate(from events: RecordingEvents, edits: FilmEdits, scale: Double = 1.8) -> [ZoomSegment] {
    guard !events.clicks.isEmpty, edits.duration > 0.4 else { return [] }
    var outputTimes = [Double]()
    var cursor = 0.0
    for span in edits.spans {
      let sp = max(0.25, span.speed)
      for click in events.clicks where click.t >= span.start && click.t <= span.end {
        outputTimes.append(cursor + (click.t - span.start) / sp)
      }
      cursor += span.length
    }
    outputTimes.sort()
    guard !outputTimes.isEmpty else { return [] }

    var clusters = [(start: Double, end: Double)]()
    for t in outputTimes {
      let segStart = max(0, t - 0.35)
      let segEnd = min(edits.duration, t + 0.95)
      if let last = clusters.last, segStart <= last.end + 0.65 {
        clusters[clusters.count - 1].end = max(last.end, segEnd)
      } else {
        clusters.append((segStart, segEnd))
      }
    }

    return clusters.compactMap { cluster in
      guard cluster.end - cluster.start >= 0.4 else { return nil }
      return ZoomSegment(start: cluster.start, end: cluster.end, scale: scale, mode: .followCursor)
    }
  }
}
