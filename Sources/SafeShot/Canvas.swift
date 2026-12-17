import SwiftUI

final class CanvasView: NSView {
  override var isFlipped: Bool { true }
  override var acceptsFirstResponder: Bool { true }
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  let source: CGImage
  let scale: CGFloat
  let controls = Controls()
  let fixed: Bool
  var crop = CGRect.zero
  var marks: [Mark] = []
  var future: [Mark] = []
  private var draft: Mark?
  private var anchor = CGPoint.zero
  private var cursor = CGPoint.zero
  private var old = CGRect.zero
  private var drag = -3  // -3 idle, -2 new, -1 move, 0..7 handle
  private var space = false
  private var flipBar = false
  private var touchingStyle = false
  private var toolbar: NSHostingView<Toolbar>!
  private var cache: [UInt32: CGImage] = [:]
  var output: ((Output) -> Void)?
  var focusScreen: (() -> Void)?
  var wantLong = false
  var locked: Bool { fixed || !marks.isEmpty }
  var handles: [CGPoint] {
    let a = crop.minX
    let b = crop.midX
    let c = crop.maxX
    let d = crop.minY
    let e = crop.midY
    let f = crop.maxY
    return [(a, d), (b, d), (c, d), (c, e), (c, f), (b, f), (a, f), (a, e)].map {
      CGPoint(x: $0.0, y: $0.1)
    }
  }
  init(_ image: CGImage, scale: CGFloat, fixed: Bool = false) {
    self.source = image
    self.scale = scale
    self.fixed = fixed
    super.init(
      frame: CGRect(
        x: 0, y: 0, width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale))
    controls.select = { [weak self] in self?.choose($0) }
    controls.updateMask = { [weak self] in self?.updateMask() }
    controls.history = { [weak self] in self?.history($0) }
    controls.action = { [weak self] in self?.output?($0) }
    toolbar = NSHostingView(rootView: Toolbar(c: controls))
    toolbar.sizingOptions = []
    toolbar.isHidden = true
    if !fixed { addSubview(toolbar) }
    if fixed { crop = bounds }
  }
  required init?(coder: NSCoder) { fatalError() }
  func attachBar(to container: NSView) {
    container.addSubview(toolbar)
    controls.compact = container.bounds.width < 660
    toolbar.frame = CGRect(x: 0, y: 0, width: container.bounds.width, height: 116)
    toolbar.autoresizingMask = [.width, .maxYMargin]
    toolbar.isHidden = false
  }
  func updateMask() {
    guard touchingStyle, controls.tool == .mask, marks.last?.tool == .mask else { return }
    let i = marks.count - 1
    cache.removeValue(forKey: marks[i].mask.seed)
    let previous = marks[i].mask
    var replacement = Mask()
    replacement.seed = previous.seed
    // Keep the confirmed padding on existing marks. A smaller default must never uncover edges.
    replacement.pad = max(previous.pad, replacement.pad)
    marks[i].mask = replacement
    needsDisplay = true
  }
  func choose(_ tool: Tool) {
    if controls.tool != tool { touchingStyle = false }
    controls.tool = tool
    UserDefaults.standard.set(tool.rawValue, forKey: "tool")
    positionBar()
    window?.makeFirstResponder(self)
    needsDisplay = true
  }
  func presentSelection() {
    if UserDefaults.standard.bool(forKey: "lastTool"),
      let tool = Tool(rawValue: UserDefaults.standard.string(forKey: "tool") ?? "")
    {
      controls.tool = tool
    }
    positionBar()
    needsDisplay = true
  }
  func positionBar() {
    guard !fixed else { return }
    controls.scroll = marks.isEmpty && crop.height * scale >= 100 && crop.width * scale >= 64
    controls.compact = bounds.width < 660
    let w: CGFloat = controls.compact ? 380 : 650
    let h: CGFloat = (controls.tool == .select ? 66 : 110) + (controls.compact ? 35 : 0)
    var y = crop.maxY + 1
    if y + h > bounds.height {
      y = crop.minY - h - 1
      if y < 0 { y = bounds.height - h - 4 }
    }
    if flipBar { y = y > bounds.midY ? 8 : bounds.height - h - 8 }
    let x = max(0, min(bounds.width - w, crop.midX - w / 2))
    toolbar.frame = CGRect(x: x, y: y, width: w, height: h)
    toolbar.isHidden = crop.isEmpty
  }
  func refresh() {
    controls.undo = !marks.isEmpty
    controls.redo = !future.isEmpty
    controls.masks = marks.filter { $0.tool == .mask }.count
    positionBar()
    needsDisplay = true
  }
  func history(_ redo: Bool) {
    touchingStyle = false
    if redo {
      if let m = future.popLast() { marks.append(m) }
    } else if let m = marks.popLast() {
      future.append(m)
    }
    refresh()
  }
  func commit(_ m: Mark) {
    touchingStyle = m.tool == .mask
    marks.append(m)
    future.removeAll()
    refresh()
  }
  func result() throws -> SafeImage {
    guard draft == nil, drag == -3, !crop.isEmpty else { throw ShotError.render }
    return try SafeImage(source: source, crop: crop, scale: scale, marks: marks)
  }
  override func draw(_ dirtyRect: NSRect) {
    guard let c = NSGraphicsContext.current?.cgContext else { return }
    c.interpolationQuality = fixed ? .high : .none
    drawImage(source, bounds, c)
    if !fixed {
      c.beginPath()
      c.addRect(bounds)
      if !crop.isEmpty { c.addRect(crop) }
      c.setFillColor(NSColor.black.withAlphaComponent(0.45).cgColor)
      c.fillPath(using: .evenOdd)
    }
    if !crop.isEmpty {
      c.saveGState()
      c.clip(to: crop)
      let all = marks + (draft.map { [$0] } ?? [])
      for m in all where m.tool != .mask { m.paint(c) }
      for m in all where m.tool == .mask {
        let a = m.mask.bounds(
          m.box, scale: scale, crop: crop.applying(.init(scaleX: scale, y: scale)).integral)
        if a.isEmpty { continue }
        let box = a.applying(.init(scaleX: 1 / scale, y: 1 / scale))
        if !dirtyRect.intersects(box) { continue }
        var image = cache[m.mask.seed]
        if image == nil {
          do {
            let r = try Raster(Int(a.width), Int(a.height))
            try r.cover(CGRect(origin: .zero, size: a.size), m.mask)
            image = try r.image()
            if draft?.mask.seed != m.mask.seed && cache.count < 24 && a.width * a.height < 1_500_000
            {
              cache[m.mask.seed] = image
            }
          } catch {
            c.setFillColor(NSColor.black.cgColor)
            c.fill(box)
          }
        }
        if let image = image { drawImage(image, box, c) }
      }
      c.restoreGState()
      if !fixed {
        c.setStrokeColor(NSColor.white.cgColor)
        c.setLineWidth(1)
        c.stroke(crop.insetBy(dx: -0.5, dy: -0.5))
        if !locked && controls.tool == .select {
          for p in handles {
            c.setFillColor(NSColor.white.cgColor)
            c.fillEllipse(in: CGRect(x: p.x - 3.5, y: p.y - 3.5, width: 7, height: 7))
          }
        }
        let r = crop.applying(.init(scaleX: scale, y: scale)).integral
        let info =
          "\(Int(r.width)) × \(Int(r.height)) px"
          + (controls.masks > 0 ? "   ·   已遮挡 \(controls.masks) 处" : "")
        badge(info, at: CGPoint(x: crop.minX, y: crop.minY > 34 ? crop.minY - 32 : crop.minY + 7))
      }
    } else if !fixed {
      badge(
        wantLong ? "框选可滚动内容  ·  避开固定导航栏  ·  Esc 退出" : "拖动框选    M 打码    Tab 移动工具栏    Esc 退出",
        at: CGPoint(x: bounds.midX - 147, y: 42))
    }
    if crop.isEmpty || drag == -2 || drag >= 0, !fixed, UserDefaults.standard.bool(forKey: "loupe"),
      cursor != .zero
    {
      let px = CGPoint(x: floor(cursor.x * scale), y: floor(cursor.y * scale))
      if let piece = source.cropping(to: CGRect(x: px.x - 7, y: px.y - 7, width: 15, height: 15)) {
        let box = CGRect(
          x: cursor.x + 124 > bounds.width ? cursor.x - 114 : cursor.x + 18,
          y: cursor.y + 124 > bounds.height ? cursor.y - 114 : cursor.y + 18, width: 90, height: 90)
        c.saveGState()
        c.addPath(CGPath(roundedRect: box, cornerWidth: 14, cornerHeight: 14, transform: nil))
        c.clip()
        drawImage(piece, box, c)
        c.setStrokeColor(NSColor.systemPink.cgColor)
        c.stroke(box.insetBy(dx: 42, dy: 42))
        c.restoreGState()
        NSColor.white.setStroke()
        NSBezierPath(roundedRect: box, xRadius: 14, yRadius: 14).stroke()
      }
    }
  }
  func drawImage(_ image: CGImage, _ r: CGRect, _ c: CGContext) {
    c.saveGState()
    c.translateBy(x: r.minX, y: r.maxY)
    c.scaleBy(x: 1, y: -1)
    c.draw(image, in: CGRect(origin: .zero, size: r.size))
    c.restoreGState()
  }
  func badge(_ s: String, at p: CGPoint) {
    let attrs: [NSAttributedString.Key: Any] = [
      .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium),
      .foregroundColor: NSColor.white,
    ]
    let w = (s as NSString).size(withAttributes: attrs).width + 20
    let rect = CGRect(x: max(2, min(bounds.width - w - 2, p.x)), y: p.y, width: w, height: 25)
    NSColor.black.withAlphaComponent(0.78).setFill()
    NSBezierPath(roundedRect: rect, xRadius: 9, yRadius: 9).fill()
    (s as NSString).draw(at: CGPoint(x: rect.minX + 10, y: rect.minY + 5), withAttributes: attrs)
  }
  func point(_ e: NSEvent) -> CGPoint { convert(e.locationInWindow, from: nil) }
  override func mouseMoved(with e: NSEvent) {
    cursor = point(e)
    if crop.isEmpty {
      NSCursor.crosshair.set()
      needsDisplay = true
    } else if controls.tool != .select && crop.contains(cursor) {
      NSCursor.crosshair.set()
    } else {
      NSCursor.arrow.set()
    }
  }
  override func mouseDown(with e: NSEvent) {
    window?.makeKey()
    window?.makeFirstResponder(self)
    focusScreen?()
    anchor = point(e)
    old = crop
    if !crop.isEmpty, crop.contains(anchor), controls.tool != .select, !space {
      let t = controls.tool
      var mark = Mark(
        tool: t, points: [anchor], width: CGFloat(controls.weight),
        color: controls.inks[controls.color])
      if t == .text {
        let alert = NSAlert()
        alert.messageText = "添加文字"
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 26))
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        alert.addButton(withTitle: "添加")
        alert.addButton(withTitle: "取消")
        alert.window.level = .popUpMenu
        if alert.runModal() == .alertFirstButtonReturn, !field.stringValue.isEmpty {
          mark.text = field.stringValue
          commit(mark)
        }
      } else if t == .number {
        mark.text = String(marks.filter { $0.tool == .number }.count + 1)
        commit(mark)
      } else {
        draft = mark
      }
      return
    }
    if !crop.isEmpty, crop.contains(anchor),
      e.clickCount == 2 && UserDefaults.standard.bool(forKey: "quick")
    {
      output?(.copy)
      return
    }
    guard !locked else { return }
    if !space, !crop.isEmpty,
      let i = handles.firstIndex(where: { hypot($0.x - anchor.x, $0.y - anchor.y) < 8 })
    {
      drag = i
    } else if crop.contains(anchor) {
      drag = -1
    } else {
      drag = -2
      crop = .zero
    }
    toolbar.isHidden = true
    future.removeAll()
    controls.redo = false
    needsDisplay = true
  }
  func moved(_ r: CGRect, dx: CGFloat, dy: CGFloat) -> CGRect {
    r.offsetBy(
      dx: max(-r.minX, min(bounds.maxX - r.maxX, dx)),
      dy: max(-r.minY, min(bounds.maxY - r.maxY, dy)))
  }
  override func mouseDragged(with e: NSEvent) {
    cursor = point(e)
    let p = CGPoint(x: max(0, min(cursor.x, bounds.width)), y: max(0, min(cursor.y, bounds.height)))
    defer { needsDisplay = true }
    if var m = draft {
      if m.tool == .pen { m.points.append(p) } else { m.points = [anchor, p] }
      draft = m
      return
    }
    if drag == -1 {
      crop = moved(old, dx: p.x - anchor.x, dy: p.y - anchor.y)
    } else if drag == -2 {
      crop =
        CGRect(x: anchor.x, y: anchor.y, width: p.x - anchor.x, height: p.y - anchor.y).standardized
    } else if drag >= 0 {
      let x1 = [0, 6, 7].contains(drag) ? p.x : old.minX
      let x2 = [2, 3, 4].contains(drag) ? p.x : old.maxX
      let y1 = [0, 1, 2].contains(drag) ? p.y : old.minY
      let y2 = [4, 5, 6].contains(drag) ? p.y : old.maxY
      crop = CGRect(x: x1, y: y1, width: x2 - x1, height: y2 - y1).standardized
    }
  }
  override func mouseUp(with e: NSEvent) {
    if let m = draft {
      draft = nil
      if m.points.count > 1 && (m.tool != .mask || !m.box.isEmpty) {
        commit(m)
      } else if m.tool == .mask {
        NSSound.beep()
      }
      needsDisplay = true
      return
    }
    guard drag != -3 else { return }
    drag = -3
    if crop.width < 5 || crop.height < 5 {
      crop = .zero
      needsDisplay = true
      return
    }
    presentSelection()
    if wantLong {
      wantLong = false
      output?(.scroll)
    }
  }
  override func keyUp(with e: NSEvent) { if e.keyCode == 49 { space = false } }
  override func keyDown(with e: NSEvent) {
    let k = e.charactersIgnoringModifiers?.lowercased() ?? ""
    if e.keyCode == 48 && !fixed && !crop.isEmpty {
      flipBar.toggle()
      positionBar()
      return
    }
    if e.keyCode == 53 {
      if draft != nil {
        draft = nil
        needsDisplay = true
      } else {
        output?(.cancel)
      }
      return
    }
    guard !crop.isEmpty, drag == -3, draft == nil else { return }
    if e.modifierFlags.contains(.command) {
      switch k {
      case "z": history(e.modifierFlags.contains(.shift))
      case "s": output?(.save)
      case "c": output?(.copy)
      default: super.keyDown(with: e)
      }
    } else if e.keyCode == 36 {
      output?(.copy)
    } else if e.keyCode == 49 {
      space = true
    } else if let t = Tool.allCases.first(where: { $0.key == k }) {
      choose(t)
    } else if !locked, (123...126).contains(e.keyCode) {
      let d = CGFloat(e.modifierFlags.contains(.shift) ? 10 : 1) / scale
      crop = moved(
        crop, dx: e.keyCode == 123 ? -d : e.keyCode == 124 ? d : 0,
        dy: e.keyCode == 125 ? d : e.keyCode == 126 ? -d : 0)
      future.removeAll()
      refresh()
    } else {
      super.keyDown(with: e)
    }
  }
}
