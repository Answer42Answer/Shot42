#if os(iOS)
  import UIKit
#else
  import AppKit
#endif

extension Mark {
  var primaryGripCount: Int {
    if (tool == .line || tool == .arrow), curved, points.count >= 3 { return points.count }
    return grips.count
  }
  var extent: CGRect {
    switch tool {
    case .number, .text:
      let font = ShotFont.systemFont(
        ofSize: tool == .number ? max(10, fontSize * 0.8) : fontSize, weight: .semibold)
      let size = (text as NSString).size(withAttributes: [.font: font])
      if tool == .text { return CGRect(origin: points[0], size: size) }
      let r = max(size.width, size.height) / 2 + 5
      return CGRect(x: points[0].x - r, y: points[0].y - r, width: 2 * r, height: 2 * r)
    case .arrow:
      if curved && points.count >= 3 {
        let curveBox = sampledCurvePoints.reduce(CGRect.null) {
          $0.union(CGRect(origin: $1, size: .zero))
        }.insetBy(dx: -width / 2, dy: -width / 2)
        if let geom = curvedArrowGeometry() {
          return geom.head.reduce(curveBox) { $0.union(CGRect(origin: $1, size: .zero)) }
        }
        return curveBox
      }
      return arrowPath.boundingBoxOfPath
    case .line:
      if curved && points.count >= 3 {
        return sampledCurvePoints.reduce(CGRect.null) {
          $0.union(CGRect(origin: $1, size: .zero))
        }.insetBy(dx: -width / 2, dy: -width / 2)
      }
      return box
    case .pen:
      return points.reduce(CGRect.null) { $0.union(CGRect(origin: $1, size: .zero)) }
    default: return box
    }
  }
  var grips: [CGPoint] {
    switch tool {
    case .line, .arrow:
      if curved && points.count >= 3 { return points + curveMidpointHandles }
      return [points[0], points.last!]
    case .text, .number: return [CGPoint(x: extent.maxX, y: extent.maxY)]
    default:
      let r = extent
      return [
        r.origin, CGPoint(x: r.maxX, y: r.minY), CGPoint(x: r.maxX, y: r.maxY),
        CGPoint(x: r.minX, y: r.maxY),
      ]
    }
  }
  func hit(_ p: CGPoint, slop: CGFloat) -> Bool {
    let d = slop + width / 2
    guard tool != .mask, extent.insetBy(dx: -d, dy: -d).contains(p) else { return false }
    switch tool {
    case .arrow:
      if curved && points.count >= 3 {
        if let geom = curvedArrowGeometry() {
          let headPath = CGMutablePath()
          headPath.addLines(between: geom.head)
          headPath.closeSubpath()
          if headPath.contains(p) { return true }
        }
        let path = CGMutablePath()
        path.addLines(between: sampledCurvePoints)
        return path.copy(strokingWithWidth: 2 * d, lineCap: .round, lineJoin: .round, miterLimit: 0)
          .contains(p)
      }
      if arrowPath.contains(p) { return true }
      let path = CGMutablePath()
      path.addLines(between: points)
      return path.copy(strokingWithWidth: 2 * d, lineCap: .round, lineJoin: .round, miterLimit: 0)
        .contains(p)
    case .line:
      let path = CGMutablePath()
      path.addLines(between: curved && points.count >= 3 ? sampledCurvePoints : points)
      return path.copy(strokingWithWidth: 2 * d, lineCap: .round, lineJoin: .round, miterLimit: 0)
        .contains(p)
    case .pen:
      let path = CGMutablePath()
      path.addLines(between: points)
      return path.copy(strokingWithWidth: 2 * d, lineCap: .round, lineJoin: .round, miterLimit: 0)
        .contains(p)
    case .rect: return !box.insetBy(dx: d, dy: d).contains(p)
    case .oval:
      return CGPath(ellipseIn: box.insetBy(dx: -d, dy: -d), transform: nil).contains(p)
        && !CGPath(ellipseIn: box.insetBy(dx: d, dy: d), transform: nil).contains(p)
    case .highlight:
      if highlightOval {
        return CGPath(ellipseIn: box.insetBy(dx: -d, dy: -d), transform: nil).contains(p)
      }
      return box.insetBy(dx: -d, dy: -d).contains(p)
    default: return true
    }
  }
  func moved(dx: CGFloat, dy: CGFloat, within crop: CGRect) -> Mark {
    let r = extent
    var m = self
    guard tool != .mask else { return m }
    let x = max(min(0, crop.minX - r.minX), min(max(0, crop.maxX - r.maxX), dx))
    let y = max(min(0, crop.minY - r.minY), min(max(0, crop.maxY - r.maxY), dy))
    m.points = points.map { CGPoint(x: $0.x + x, y: $0.y + y) }
    return m
  }
  func adjusted(_ handle: Int, to p: CGPoint) -> Mark {
    var m = self
    guard tool != .mask, grips.indices.contains(handle) else { return m }
    switch tool {
    case .text, .number:
      let origin = points[0]
      m.fontSize = min(
        120,
        max(
          8,
          fontSize * hypot(p.x - origin.x, p.y - origin.y)
            / max(1, hypot(grips[0].x - origin.x, grips[0].y - origin.y))))
    case .arrow, .line:
      if curved && points.count == 3 && handle == 3 {
        m.points = [points[0], p, points[1], points[2]]
      } else if curved && points.count == 3 && handle == 4 {
        m.points = [points[0], points[1], p, points[2]]
      } else if points.indices.contains(handle) {
        m.points[handle] = p
      }
    default:
      let pivot = grips[(handle + 2) % 4]
      let start = grips[handle]
      func resize(_ v: CGFloat, _ old: CGFloat, _ new: CGFloat, _ zero: CGFloat) -> CGFloat {
        abs(old - zero) < 0.01 ? v : zero + (v - zero) * (new - zero) / (old - zero)
      }
      m.points = points.map {
        CGPoint(x: resize($0.x, start.x, p.x, pivot.x), y: resize($0.y, start.y, p.y, pivot.y))
      }
    }
    return m
  }
}

// COW snapshots share stroke point buffers. The original image is never in history.
struct EditHistory {
  private var past = [[Mark]]()
  private var future = [[Mark]]()
  private(set) var marks: [Mark]
  init(marks: [Mark] = []) { self.marks = marks }
  var canUndo: Bool { !past.isEmpty }
  var canRedo: Bool { !future.isEmpty }
  mutating func replace(_ new: [Mark]) {
    guard marks != new else { return }
    past.append(marks)
    if past.count > 100 { past.removeFirst() }
    marks = new
    future.removeAll()
  }
  mutating func travel(redo: Bool) {
    if redo {
      if let next = future.popLast() {
        past.append(marks)
        marks = next
      }
    } else if let previous = past.popLast() {
      future.append(marks)
      marks = previous
    }
  }
  mutating func resetCrop() { if marks.isEmpty { self = EditHistory() } }
}
