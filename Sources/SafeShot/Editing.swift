import AppKit

struct EditorLayout {
  static let fullBarWidth: CGFloat = 708
  let panel: CGRect
  let viewport: CGRect
  let barHeight: CGFloat
  let zoom: CGFloat

  init(image: CGSize, available: CGRect, displayScale: CGFloat = 1) {
    let width = max(1, available.width - 32)
    barHeight = width < Self.fullBarWidth ? 178 : 132
    let height = max(1, available.height - barHeight - 26)
    // Long captures stay readable and scroll vertically.
    let fitWidth = min(1, width / image.width)
    zoom = image.height > 3 * image.width ? fitWidth : min(fitWidth, height / image.height)
    // Fit to whole display pixels so AppKit can't round a scaled edge inward.
    let w = min(ceil(image.width * zoom * displayScale) / displayScale, width)
    let h = min(ceil(image.height * zoom * displayScale) / displayScale, height)
    let total = max(min(width, Self.fullBarWidth), ceil(w))
    let panelHeight = ceil(h) + barHeight
    viewport = CGRect(x: floor((total - w) / 2), y: barHeight, width: w, height: h)
    panel = CGRect(
      x: floor(available.midX - total / 2),
      y: floor(available.midY - panelHeight / 2), width: total, height: panelHeight)
  }

  @MainActor func makePanel(for canvas: CanvasView) -> ShotPanel {
    let w = ShotPanel(panel)
    w.level = .floating
    w.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
    w.title = "Safe Shot 编辑器"
    w.hasShadow = false  // The transparent window also spans the space around the toolbar.
    w.animationBehavior = .none
    let container = NSView(frame: CGRect(origin: .zero, size: panel.size))
    let scroller = NSScrollView(frame: viewport)
    scroller.contentView = CenterClipView(frame: scroller.bounds)
    scroller.borderType = .noBorder
    scroller.focusRingType = .none
    scroller.contentView.focusRingType = .none
    canvas.focusRingType = .none
    scroller.automaticallyAdjustsContentInsets = false
    scroller.autoresizingMask = [.width, .height]
    scroller.scrollerStyle = .overlay
    scroller.autohidesScrollers = true
    scroller.hasVerticalScroller = true
    scroller.hasHorizontalScroller = true
    scroller.allowsMagnification = true
    scroller.minMagnification = min(0.02, zoom)
    scroller.maxMagnification = 16
    scroller.drawsBackground = false
    scroller.contentView.drawsBackground = false
    scroller.documentView = canvas
    container.addSubview(scroller)
    canvas.attachBar(to: container, height: barHeight)
    canvas.presentSelection()
    w.contentView = container
    w.initialFirstResponder = canvas

    // Resolve the final viewport while hidden so the first visible frame is already fitted.
    container.layoutSubtreeIfNeeded()
    scroller.magnification = zoom
    let clip = scroller.contentView
    clip.scroll(to: clip.constrainBoundsRect(CGRect(origin: .zero, size: clip.bounds.size)).origin)
    scroller.reflectScrolledClipView(clip)
    container.layoutSubtreeIfNeeded()
    w.makeFirstResponder(canvas)
    return w
  }
}

// Only unredacted annotations can round-trip through a preview. Once a mask
// is applied, the card owns just the flattened pixels, never the original.
struct PreviewLayers {
  let image: CGImage
  let scale: CGFloat
  let marks: [Mark]
}

extension Mark {
  var extent: CGRect {
    switch tool {
    case .number, .text:
      let font = NSFont.systemFont(
        ofSize: tool == .number ? max(10, fontSize * 0.8) : fontSize, weight: .semibold)
      let size = (text as NSString).size(withAttributes: [.font: font])
      if tool == .text { return CGRect(origin: points[0], size: size) }
      let r = max(size.width, size.height) / 2 + 5
      return CGRect(x: points[0].x - r, y: points[0].y - r, width: 2 * r, height: 2 * r)
    case .arrow: return arrowPath.boundingBoxOfPath
    case .pen:
      return points.reduce(CGRect.null) { $0.union(CGRect(origin: $1, size: .zero)) }
    default: return box
    }
  }
  var grips: [CGPoint] {
    switch tool {
    case .line, .arrow: return [points[0], points.last!]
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
    case .arrow where arrowPath.contains(p): return true
    case .line, .arrow, .pen:
      let path = CGMutablePath()
      path.addLines(between: points)
      return path.copy(strokingWithWidth: 2 * d, lineCap: .round, lineJoin: .round, miterLimit: 0)
        .contains(p)
    case .rect: return !box.insetBy(dx: d, dy: d).contains(p)
    case .oval:
      return CGPath(ellipseIn: box.insetBy(dx: -d, dy: -d), transform: nil).contains(p)
        && !CGPath(ellipseIn: box.insetBy(dx: d, dy: d), transform: nil).contains(p)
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
    case .arrow, .line: m.points[handle] = p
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

final class CenterClipView: NSClipView {
  override var isFlipped: Bool { true }
  override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
    var r = super.constrainBoundsRect(proposedBounds)
    guard let f = documentView?.frame else { return r }
    // Round positive margins down so subpoint gaps never clip the opposite edge.
    if f.width < r.width { r.origin.x = -floor((r.width - f.width) / 2) }
    if f.height < r.height { r.origin.y = -floor((r.height - f.height) / 2) }
    return r
  }
}
