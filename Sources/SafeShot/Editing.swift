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
  static let toolWidth: CGFloat = 584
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
    w.title = tr("Shot42 编辑器", "Shot42 Editor")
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
  var watermark: Watermark? = nil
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
