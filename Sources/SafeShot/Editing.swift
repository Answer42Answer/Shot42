import AppKit

// Still screenshots, scrolling screenshots and recording use display-local, top-left points.
enum SelectionOverlay {
  static func dim(in context: CGContext, bounds: CGRect, opening: CGRect) {
    context.beginPath()
    context.addRect(bounds)
    if opening.intersects(bounds) { context.addRect(opening.intersection(bounds)) }
    context.setFillColor(NSColor.black.withAlphaComponent(0.45).cgColor)
    context.fillPath(using: .evenOdd)
  }

  static func outline(in context: CGContext, opening: CGRect) {
    context.setStrokeColor(NSColor.black.withAlphaComponent(0.25).cgColor)
    context.setLineWidth(2)
    context.stroke(opening.insetBy(dx: -1, dy: -1))
    context.setStrokeColor(NSColor.white.cgColor)
    context.setLineWidth(1)
    context.stroke(opening.insetBy(dx: -0.5, dy: -0.5))
  }
}

struct SelectionLayout {
  let tools: CGRect

  init(crop: CGRect, bounds: CGRect, expanded: Bool, flipped: Bool) {
    let width = min(EditorLayout.toolWidth, bounds.width)
    let height = expanded ? EditorLayout.expandedHeight : 70
    let x = min(bounds.maxX - width, max(bounds.minX, floor(crop.midX - width / 2)))
    let gap: CGFloat = 8
    let below = crop.maxY + gap
    let above = crop.minY - gap - height
    let bottom = bounds.maxY - height
    let y: CGFloat
    if below <= bottom {
      y = flipped ? bounds.minY : below
    } else if above >= bounds.minY {
      y = flipped ? bottom : above
    } else {
      // Inset from a full-height selection so the middle resize handles stay usable.
      y =
        flipped
        ? min(bottom, max(bounds.minY, crop.minY + gap))
        : max(bounds.minY, min(bottom, crop.maxY - gap - height))
    }
    tools = CGRect(x: x, y: y, width: width, height: height)
  }
}

struct EditorLayout {
  static let toolWidth: CGFloat = 540
  static let expandedHeight: CGFloat = 116
  static let shadowInset: CGFloat = 24
  let panel: CGRect
  let viewport: CGRect
  let annotationBar: CGRect
  let zoom: CGFloat

  init(image: CGSize, available: CGRect, displayScale: CGFloat = 1, anchor: CGRect? = nil) {
    // Reserve the second row below the tools so changing tools never moves the image.
    let top = Self.shadowInset
    let bottom = Self.expandedHeight
    let toolbarWidth = min(available.width, Self.toolWidth)
    let width = max(1, available.width - 2 * Self.shadowInset)
    let height = max(1, available.height - top - bottom - 8)
    // Long captures stay readable and scroll vertically.
    let fitWidth = min(1, width / image.width)
    zoom = image.height > 3 * image.width ? fitWidth : min(fitWidth, height / image.height)
    // Fit to whole display pixels so AppKit can't round a scaled edge inward.
    let w = min(ceil(image.width * zoom * displayScale) / displayScale, width)
    let h = min(ceil(image.height * zoom * displayScale) / displayScale, height)
    let total = max(toolbarWidth, ceil(w) + 2 * Self.shadowInset)
    let barX = floor((total - toolbarWidth) / 2)
    let panelHeight = top + ceil(h) + bottom
    annotationBar = CGRect(x: barX, y: 0, width: toolbarWidth, height: bottom)
    viewport = CGRect(x: floor((total - w) / 2), y: bottom, width: w, height: h)
    // Place the screenshot over its source when there is room for the toolbar.
    // Keep the controls on this display when the selection touches an edge.
    let x: CGFloat
    let y: CGFloat
    if let anchor {
      x = anchor.midX - viewport.midX
      y = anchor.midY - viewport.midY
    } else {
      x = available.midX - total / 2
      y = available.midY - panelHeight / 2
    }
    panel = CGRect(
      x: max(available.minX, min(available.maxX - total, floor(x))),
      y: max(available.minY, min(available.maxY - panelHeight, floor(y))),
      width: total, height: panelHeight)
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
    let shadow = EditorShadow(frame: container.bounds)
    container.addSubview(shadow)
    container.addSubview(scroller)
    canvas.attachToolbar(to: container, layout: self)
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
    shadow.follow(clip)
    w.makeFirstResponder(canvas)
    return w
  }
}

// A separate view keeps the shadow out of the canvas, toolbar and exported pixels.
final class EditorShadow: NSView {
  private var imageRect = CGRect.zero
  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  func follow(_ clip: NSClipView) {
    clip.postsBoundsChangedNotifications = true
    NotificationCenter.default.addObserver(
      self, selector: #selector(boundsChanged), name: NSView.boundsDidChangeNotification,
      object: clip)
    update(from: clip)
  }

  @objc private func boundsChanged(_ note: Notification) {
    if let clip = note.object as? NSClipView { update(from: clip) }
  }

  private func update(from clip: NSClipView) {
    guard let document = clip.documentView else { return }
    let visible = convert(document.bounds, from: document).intersection(
      convert(clip.bounds, from: clip))
    guard imageRect != visible else { return }
    imageRect = visible
    needsDisplay = true
  }

  override func draw(_ dirtyRect: NSRect) {
    guard !imageRect.isEmpty, let c = NSGraphicsContext.current?.cgContext else { return }
    c.saveGState()
    defer { c.restoreGState() }
    // Cut out the interior so transparent pixels stay clear even when zoomed out.
    c.addRect(bounds)
    c.addRect(imageRect)
    c.clip(using: .evenOdd)
    c.setFillColor(gray: 0, alpha: 1)
    func cast(blur: CGFloat, drop: CGFloat, opacity: CGFloat) {
      c.setShadow(
        offset: CGSize(width: 0, height: -drop), blur: blur,
        color: CGColor(gray: 0, alpha: opacity))
      c.fill(imageRect)
    }
    cast(blur: 18, drop: 5, opacity: 0.30)
    cast(blur: 4, drop: 1, opacity: 0.20)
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
