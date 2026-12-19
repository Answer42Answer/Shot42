import SwiftUI

@MainActor final class Edits: ObservableObject {
  @Published var tool = Tool.select
  @Published var history = EditHistory()
  @Published var selection: Int?
  @Published var color = 0
  @Published var mode = Mode.pixel
  @Published var cropping = false
  @Published var crop: CGRect?
  @Published var watermark = Watermark.current
  @Published var textPoint: CGPoint?
  @Published var brushSize = 32.0
  var label = ""
  var textSize: CGFloat = 20
  var textBounds = CGRect.zero
  let colors: [UIColor] = [
    .systemRed, .systemOrange, .systemGreen, .systemBlue, .systemPurple, .white, .black,
  ]
  var marks: [Mark] { history.marks }
  var selected: Mark? { selection.flatMap { marks.indices.contains($0) ? marks[$0] : nil } }
  func add(_ m: Mark) {
    history.replace(marks + [m])
    selection = (m.tool == .mask || m.tool == .pen) ? nil : marks.count - 1
    if selection != nil && m.tool != .number { tool = .select }
  }
  func remove() {
    guard let i = selection, marks.indices.contains(i) else { return }
    var copy = marks
    copy.remove(at: i)
    history.replace(copy)
    selection = nil
  }
  func change(_ i: Int, _ m: Mark) {
    guard marks.indices.contains(i) else { return }
    var copy = marks
    copy[i] = m
    history.replace(copy)
  }
  func select(_ t: Tool) {
    tool = t
    cropping = false
    selection = nil
  }
  func startText(at point: CGPoint, index: Int? = nil, size: CGFloat, bounds: CGRect) {
    selection = index
    textBounds = bounds
    textSize = selected?.fontSize ?? size
    label = selected?.text ?? ""
    textPoint = point
  }
  func finishText(cancel: Bool = false) {
    guard let point = textPoint else { return }
    defer {
      label = ""
      textPoint = nil
      tool = .select
    }
    guard !cancel, !label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
    var mark =
      selected
      ?? Mark(tool: .text, points: [point], width: 3, color: colors[color], fontSize: textSize)
    guard mark.tool == .text else { return }
    mark.text = label
    let size = mark.extent.size
    mark.fontSize *= min(
      1, textBounds.width / max(size.width, 1), textBounds.height / max(size.height, 1))
    let rect = mark.extent
    mark.points[0] = CGPoint(
      x: max(0, min(point.x, textBounds.width - rect.width)),
      y: max(0, min(point.y, textBounds.height - rect.height)))
    if let i = selection { change(i, mark) } else { add(mark) }
  }
}

struct ImageStage: UIViewRepresentable {
  let image: CGImage
  @ObservedObject var edits: Edits
  func makeUIView(context: Context) -> Stage {
    let view = Stage(image: image, edits: edits)
    view.accessibilityIdentifier = "editor-canvas"
    return view
  }
  func updateUIView(_ view: Stage, context: Context) { view.refresh() }
}

private final class Overlay: UIView {
  weak var stage: Stage?
  override func draw(_ rect: CGRect) {
    guard let stage, let c = UIGraphicsGetCurrentContext() else { return }
    stage.paint(c)
  }
}

final class Stage: UIView, UIScrollViewDelegate, UIGestureRecognizerDelegate, UITextFieldDelegate {
  private let scroll = UIScrollView()
  private let photo = UIImageView()
  private let overlay = Overlay()
  private let field = UITextField()
  private var touchDown: CGPoint?
  private let image: CGImage
  private let edits: Edits
  private var lastSize = CGSize.zero
  private var draft: Mark?
  private var start: CGPoint?
  private var moveIndex: Int?
  private var handle: Int?
  private var cropDraft: CGRect?
  private var cache: [UInt32: (MaskPatch, CGImage)] = [:]
  private var paper: CGRect { photo.bounds }
  private var zoom: CGFloat { max(0.001, scroll.zoomScale) }
  private var line: CGFloat { max(1, min(paper.width, paper.height) / 140) }
  private lazy var pen = UIPanGestureRecognizer(target: self, action: #selector(drawGesture))
  init(image: CGImage, edits: Edits) {
    self.image = image
    self.edits = edits
    super.init(frame: .zero)
    clipsToBounds = true
    addSubview(scroll)
    photo.image = UIImage(cgImage: image)
    photo.frame = CGRect(x: 0, y: 0, width: image.width, height: image.height)
    scroll.addSubview(photo)
    scroll.contentSize = paper.size
    scroll.contentInsetAdjustmentBehavior = .never
    scroll.delegate = self
    overlay.stage = self
    overlay.isUserInteractionEnabled = false
    overlay.isOpaque = false
    overlay.backgroundColor = .clear
    addSubview(overlay)
    pen.maximumNumberOfTouches = 1
    pen.delegate = self
    scroll.addGestureRecognizer(pen)
    scroll.panGestureRecognizer.require(toFail: pen)
    let tap = UITapGestureRecognizer(target: self, action: #selector(tapped))
    scroll.addGestureRecognizer(tap)
    field.isHidden = true
    field.accessibilityIdentifier = "inline-label"
    field.placeholder = tr("输入文字", "Type here")
    field.returnKeyType = .done
    field.delegate = self
    field.tintColor = UIColor(iris)
    field.layer.cornerRadius = 7
    field.layer.borderWidth = 1.5
    field.layer.borderColor = UIColor(iris).cgColor
    field.leftView = UIView(frame: CGRect(x: 0, y: 0, width: 6, height: 1))
    field.leftViewMode = .always
    field.addTarget(self, action: #selector(textChanged), for: .editingChanged)
    addSubview(field)
  }
  required init?(coder: NSCoder) { fatalError() }
  override func layoutSubviews() {
    super.layoutSubviews()
    guard bounds.size != lastSize, bounds.width > 0, bounds.height > 0 else { return }
    let first = lastSize == .zero
    let oldCenter = photo.convert(
      CGPoint(x: scroll.bounds.midX, y: scroll.bounds.midY), from: scroll)
    let oldZoom = zoom
    let wasFit = abs(oldZoom - scroll.minimumZoomScale) < 0.001
    lastSize = bounds.size
    scroll.frame = bounds
    overlay.frame = bounds
    let fit = min(bounds.width / paper.width, bounds.height / paper.height)
    scroll.minimumZoomScale = fit
    let initial =
      paper.height > paper.width * 2.5
      ? bounds.width / paper.width
      : paper.width > paper.height * 2.5 ? bounds.height / paper.height : fit
    scroll.maximumZoomScale = max(initial * 6, 2)
    scroll.zoomScale =
      first || (wasFit && edits.textPoint == nil)
      ? initial : min(scroll.maximumZoomScale, max(fit, oldZoom))
    centerContent()
    if first {
      scroll.setContentOffset(
        CGPoint(x: -scroll.contentInset.left, y: -scroll.contentInset.top), animated: false)
    } else {
      let center = edits.textPoint ?? oldCenter
      let inset = scroll.contentInset
      let maxX = scroll.contentSize.width - bounds.width + inset.right
      let maxY = scroll.contentSize.height - bounds.height + inset.bottom
      scroll.contentOffset = CGPoint(
        x: max(-inset.left, min(maxX, center.x * zoom - bounds.midX)),
        y: max(-inset.top, min(maxY, center.y * zoom - bounds.midY)))
    }
    placeField()
  }
  private func centerContent() {
    let dx = max(0, (bounds.width - scroll.contentSize.width) / 2)
    let dy = max(0, (bounds.height - scroll.contentSize.height) / 2)
    scroll.contentInset = UIEdgeInsets(top: dy, left: dx, bottom: dy, right: dx)
    overlay.setNeedsDisplay()
  }
  func viewForZooming(in scrollView: UIScrollView) -> UIView? { photo }
  func scrollViewDidZoom(_ scrollView: UIScrollView) { centerContent() }
  func scrollViewDidScroll(_ scrollView: UIScrollView) { overlay.setNeedsDisplay() }
  func refresh() {
    overlay.setNeedsDisplay()
    if edits.textPoint != nil {
      if field.isHidden {
        field.text = edits.label
        field.isHidden = false
        scroll.isScrollEnabled = false
        placeField()
        field.becomeFirstResponder()
      } else {
        placeField()
      }
    } else if !field.isHidden {
      field.resignFirstResponder()
      field.isHidden = true
      scroll.isScrollEnabled = true
    }
  }
  @objc private func textChanged() {
    edits.label = field.text ?? ""
    placeField()
  }
  func textFieldShouldReturn(_ textField: UITextField) -> Bool {
    edits.finishText()
    return true
  }
  private func placeField() {
    guard let point = edits.textPoint, !field.isHidden, bounds.width > 1 else { return }
    let p = photo.convert(point, to: self)
    let font = UIFont.systemFont(ofSize: min(56, max(17, edits.textSize * zoom)), weight: .semibold)
    let color = edits.selected?.color ?? edits.colors[edits.color]
    field.font = font
    field.textColor = color
    field.backgroundColor = (color == .white ? UIColor.black : UIColor.white).withAlphaComponent(
      0.87)
    let length = ((field.text ?? "") as NSString).size(withAttributes: [.font: font]).width
    let w = min(bounds.width - 8, max(124, length + 30))
    let h = max(44, font.lineHeight + 12)
    field.frame = CGRect(
      x: min(bounds.width - w - 4, max(4, p.x - 6)),
      y: min(bounds.height - h - 4, max(4, p.y - (h - font.lineHeight) / 2)), width: w, height: h)
  }
  private func hit(_ p: CGPoint) -> Int? {
    let order = edits.marks.indices.reversed()
    if let i = order.first(where: { edits.marks[$0].tool != .highlight && edits.marks[$0].hit(p, slop: 20 / zoom) }) {
      return i
    }
    if let i = order.first(where: { edits.marks[$0].tool == .highlight && edits.marks[$0].hit(p, slop: 20 / zoom) }) {
      return i
    }
    return order.first { i in
      let m = edits.marks[i]
      if m.tool == .rect { return m.box.contains(p) }
      if m.tool == .oval { return CGPath(ellipseIn: m.box, transform: nil).contains(p) }
      return false
    }
  }
  private func grip(_ p: CGPoint) -> Int? {
    guard let mark = edits.selected else { return nil }
    let grips = mark.grips
    let distances = grips.map { hypot($0.x - p.x, $0.y - p.y) * zoom }
    guard let index = distances.indices.min(by: { distances[$0] < distances[$1] }),
      distances[index] <= 25
    else { return nil }
    // Keep the center of a short arrow or small box available for moving.
    let center = CGPoint(x: mark.extent.midX, y: mark.extent.midY)
    let d = hypot(center.x - p.x, center.y - p.y) * zoom
    return d < min(14, distances[index]) ? nil : index
  }
  func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch)
    -> Bool
  {
    if gestureRecognizer === pen { touchDown = touch.location(in: photo) }
    return true
  }
  override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
    guard gestureRecognizer === pen else { return true }
    guard edits.textPoint == nil else { return false }
    let p = touchDown ?? pen.location(in: photo)
    if edits.tool == .select && !edits.cropping { return grip(p) != nil || hit(p) != nil }
    guard paper.contains(p) else { return false }
    return edits.cropping || (edits.tool != .text && edits.tool != .number)
  }
  private func stroke(at p: CGPoint) -> Mark {
    var mask = Mask()
    mask.mode = edits.mode
    mask.pad = 2
    mask.step = min(64, max(5, Int(7 / zoom)))
    return Mark(
      tool: .mask, points: [p], width: max(2, edits.brushSize / zoom),
      color: .clear, mask: mask, brush: true)
  }
  @objc private func tapped(_ tap: UITapGestureRecognizer) {
    if edits.textPoint != nil {
      edits.finishText()
      return
    }
    let p = tap.location(in: photo)
    guard !edits.cropping else { return }
    if edits.tool == .select || edits.tool == .text {
      if let index = hit(p), edits.marks[index].tool == .text {
        let mark = edits.marks[index]
        edits.startText(at: mark.points[0], index: index, size: mark.fontSize, bounds: paper)
        return
      }
      if edits.tool == .select {
        edits.selection = hit(p)
        if let mark = edits.selected, let color = edits.colors.firstIndex(of: mark.color) {
          edits.color = color
        }
        return
      }
    }
    guard paper.contains(p) else { return }
    switch edits.tool {
    case .mask: edits.add(stroke(at: p))
    case .text: edits.startText(at: p, size: max(10, 22 / zoom), bounds: paper)
    case .number:
      let n = edits.marks.filter { $0.tool == .number }.compactMap { Int($0.text) }.max() ?? 0
      edits.add(
        Mark(
          tool: .number, points: [p], width: line, color: edits.colors[edits.color],
          text: "\(n+1)", fontSize: line * 7))
    default: break
    }
  }
  private func clamped(_ p: CGPoint) -> CGPoint {
    CGPoint(x: min(max(0, p.x), paper.width), y: min(max(0, p.y), paper.height))
  }
  @objc private func drawGesture(_ g: UIPanGestureRecognizer) {
    let raw = g.location(in: photo)
    let p = clamped(raw)
    defer { overlay.setNeedsDisplay() }
    if g.state == .began {
      let a = touchDown ?? p
      start = a
      if edits.cropping {
        cropDraft = CGRect(origin: a, size: .zero)
      } else if edits.tool == .select {
        handle = grip(a)
        moveIndex = handle == nil ? hit(a) : edits.selection
        edits.selection = moveIndex
      } else {
        draft =
          edits.tool == .mask
          ? stroke(at: a)
          : Mark(tool: edits.tool, points: [a, p], width: line, color: edits.colors[edits.color])
        edits.selection = nil
      }
    }
    guard let start else { return }
    if g.state == .cancelled || g.state == .failed || g.numberOfTouches > 1 {
      reset()
      return
    }
    if edits.cropping {
      cropDraft = CGRect(x: start.x, y: start.y, width: p.x - start.x, height: p.y - start.y)
        .standardized.integral.intersection(paper)
    } else if let i = moveIndex, edits.marks.indices.contains(i) {
      let mark = edits.marks[i]
      let dx = raw.x - start.x
      let dy = raw.y - start.y
      if let handle {
        let anchor = mark.grips[handle]
        draft = mark.adjusted(handle, to: clamped(CGPoint(x: anchor.x + dx, y: anchor.y + dy)))
      } else {
        draft = mark.moved(dx: dx, dy: dy, within: paper)
      }
    } else if draft?.tool == .pen || draft?.brush == true {
      if draft?.points.last != p { draft?.points.append(p) }
    } else {
      draft?.points[1] = p
    }
    if g.state == .ended {
      if let r = cropDraft, r.width >= 4, r.height >= 4 {
        edits.crop = r
        edits.cropping = false
      } else if let draft {
        if let i = moveIndex {
          edits.change(i, draft)
        } else if draft.brush || draft.tool == .pen || draft.tool == .arrow || draft.tool == .line
          || !draft.box.isEmpty
        {
          edits.add(draft)
        }
      }
      reset()
    }
  }
  private func reset() {
    start = nil
    draft = nil
    moveIndex = nil
    handle = nil
    cropDraft = nil
  }
  fileprivate func paint(_ c: CGContext) {
    c.saveGState()
    defer { c.restoreGState() }
    let origin = photo.convert(.zero as CGPoint, to: overlay)
    c.translateBy(x: origin.x, y: origin.y)
    c.scaleBy(x: zoom, y: zoom)
    c.saveGState()
    c.clip(to: paper)
    var list = edits.marks
    if let draft {
      if let moveIndex, list.indices.contains(moveIndex) {
        list[moveIndex] = draft
      } else {
        list.append(draft)
      }
    }
    Mark.paintHighlights(list, in: c, bounds: paper)
    for (i, m) in list.enumerated() where m.tool != .mask && m.tool != .highlight {
      if edits.textPoint == nil || edits.selection != i { m.paint(c) }
    }
    let visible = c.boundingBoxOfClipPath
    for patch in MaskPatch.prepare(list, source: image, scale: 1, region: paper)
    where visible.intersects(patch.area) {
      let area = patch.area
      do {
        let img: CGImage
        if let stroke = patch.stroke {
          if let old = cache[patch.mask.seed], old.0.mask == patch.mask, old.0.tones == patch.tones
          {
            img = old.1
          } else {
            img = try patch.texture()
            if cache.count >= 16 { cache.removeAll() }
            cache[patch.mask.seed] = (patch, img)
          }
          stroke.fill(c, tile: img)
          continue
        }
        if let old = cache[patch.mask.seed], old.0 == patch {
          img = old.1
        } else {
          let raster = try Raster(Int(area.width), Int(area.height))
          try raster.cover(CGRect(origin: .zero, size: area.size), patch.mask, tones: patch.tones)
          img = try raster.image()
          if cache.count < 16, area.width * area.height < 800_000 {
            cache[patch.mask.seed] = (patch, img)
          }
        }
        UIImage(cgImage: img).draw(in: area)
      } catch {
        c.setFillColor(UIColor.black.cgColor)
        c.fill(area)
      }
    }
    let target = cropDraft ?? edits.crop ?? paper
    try? edits.watermark.draw(in: c, bounds: target)
    c.setStrokeColor(UIColor.systemBlue.cgColor)
    c.setLineWidth(1.5 / zoom)
    if target != paper {
      c.addRect(paper)
      c.addRect(target)
      c.setFillColor(UIColor.black.withAlphaComponent(0.58).cgColor)
      c.fillPath(using: .evenOdd)
      c.stroke(target)
    }
    c.restoreGState()
    if let draft, draft.brush, let point = draft.points.last {
      let radius = draft.width / 2
      c.setStrokeColor(UIColor.white.cgColor)
      c.setLineWidth(1.5 / zoom)
      c.strokeEllipse(in: CGRect(origin: point, size: .zero).insetBy(dx: -radius, dy: -radius))
    }
    if edits.textPoint == nil, let i = edits.selection, list.indices.contains(i) {
      let mark = list[i]
      c.setStrokeColor(UIColor(iris).cgColor)
      c.setLineWidth(2 / zoom)
      if mark.tool != .arrow && mark.tool != .line {
        c.stroke(mark.extent.insetBy(dx: -3 / zoom, dy: -3 / zoom))
      }
      c.setFillColor(UIColor.white.cgColor)
      for p in mark.grips {
        let rect = CGRect(x: p.x - 8 / zoom, y: p.y - 8 / zoom, width: 16 / zoom, height: 16 / zoom)
        c.fillEllipse(in: rect)
        c.strokeEllipse(in: rect)
      }
    }
  }
}
