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
  private var edits = EditHistory()
  var marks: [Mark] { edits.marks }
  private var selected: Int?
  private var manipulation: (index: Int, grip: Int?, original: Mark)?
  private var moving: Mark?
  private var zoom: CGFloat { enclosingScrollView?.magnification ?? 1 }
  private var textField: NSTextField?
  private var editingText: Mark?
  private var textIndex: Int?
  private var selection: Mark? {
    selected.flatMap { marks.indices.contains($0) ? moving ?? marks[$0] : nil }
  }
  private var isEditing: Bool { draft != nil || manipulation != nil || drag != -3 }

  private var draft: Mark?
  private var anchor = CGPoint.zero
  private var cursor: CGPoint?
  private var translationStart: (pointer: CGPoint, anchor: CGPoint, selection: CGRect)?
  private var old = CGRect.zero
  private var drag = -3  // -3 idle, -2 new, -1 move, 0..7 handle
  private var space = false
  private var flipBar = false
  private var windowShot: (image: CGImage, source: ScrollSource)?
  var selectedWindow: ScrollSource? {
    guard let windowShot, crop == windowShot.source.area else { return nil }
    return windowShot.source
  }
  private var touchingStyle = false
  private var toolbar: NSHostingView<Toolbar>!
  private var cache: [UInt32: (patch: MaskPatch, image: CGImage)] = [:]
  private var prepared: [MaskPatch]?
  private var ocrCacheKey: String?
  private var ocrRunningKey: String?
  private var ocrTask: Task<Void, Never>?
  private var ocrPrewarmWork: DispatchWorkItem?
  private(set) var copiedColorFormat: ColorCopyFormat?
  private var copiedColorResetWork: DispatchWorkItem?
  private var showLoupeCached = UserDefaults.standard.bool(forKey: "loupe")
  private var lastCursor: NSCursor?
  private var panAnchor: (windowPoint: CGPoint, scrollOrigin: CGPoint)?
  private var highlightDragStartMarks: [Mark]?
  var isWindowedStudio = false
  var onZoomRequest: ((CGFloat?) -> Void)?
  var onToggleSidebar: (() -> Void)?
  var freshCapture = false
  #if DEBUG
    var textClipboard: NSPasteboard?
  #endif
  var output: ((Output) -> Void)?
  var commitScreen: (() -> Void)?
  var activatePointer: (() -> Void)?
  var routeOutsidePointer: ((CGPoint) -> Void)?
  var activePointerPoint: CGPoint? { cursor }
  var awaitingSelection: Bool { !fixed && crop.isEmpty && !isEditing && textField == nil }
  var wantLong = false
  var completeOnRelease = false
  var windowTargets: [WindowPicker.Candidate] = []
  var pickWindow: ((CGWindowID) -> Void)?
  var broadcastHover: ((CGWindowID?) -> Void)?
  private(set) var hoverTarget: WindowPicker.Candidate?
  private var pendingWindow: CGWindowID?
  private var hoverLocation: CGPoint?
  func showTarget(_ id: CGWindowID?) {
    guard hoverTarget?.id != id else { return }
    hoverTarget = windowTargets.first { $0.id == id }
    needsDisplay = true
  }
  func trackWindow(at p: CGPoint, cycle: Bool = false) {
    guard pickWindow != nil, crop.isEmpty, !isEditing else { return }
    if !cycle, hoverLocation == p, hoverTarget != nil { return }
    hoverLocation = p
    let id: CGWindowID?
    if cycle {
      let options = windowTargets.filter { $0.rect.contains(p) }
      if let i = options.firstIndex(where: { $0.id == hoverTarget?.id }) {
        id = options[(i + 1) % options.count].id
      } else {
        id = options.first?.id
      }
    } else {
      id = windowTargets.first { $0.rect.contains(p) }?.id
    }
    if id != hoverTarget?.id {
      showTarget(id)
      broadcastHover?(id)
    }
  }
  private func containsPointer(_ p: CGPoint) -> Bool {
    p.x >= bounds.minX && p.x <= bounds.maxX && p.y >= bounds.minY && p.y <= bounds.maxY
  }
  func clearPointer() {
    guard cursor != nil || hoverLocation != nil || hoverTarget != nil || copiedColorFormat != nil
    else { return }
    copiedColorResetWork?.cancel()
    copiedColorResetWork = nil
    copiedColorFormat = nil
    cursor = nil
    hoverLocation = nil
    hoverTarget = nil
    needsDisplay = true
  }
  func primePointer(at point: CGPoint) {
    guard !fixed else { return }
    guard containsPointer(point) else {
      clearPointer()
      return
    }
    activatePointer?()
    cursor = point
    if crop.isEmpty { trackWindow(at: point) }
    NSCursor.crosshair.set()
    needsDisplay = true
  }
  func currentColorSample() -> PixelColorSample? {
    let candidate =
      cursor ?? hoverLocation
      ?? window.map { convert($0.mouseLocationOutsideOfEventStream, from: nil) }
    guard let p = candidate, bounds.contains(p) else { return nil }
    return PixelColorSample.sample(from: source, point: p, scale: scale)
  }
  @discardableResult
  private func copyHoveredColor(_ format: ColorCopyFormat) -> Bool {
    guard let sample = currentColorSample() else { return false }
    copyPlainText(format == .hex ? sample.hexString : sample.rgbString)
    copiedColorFormat = format
    copiedColorResetWork?.cancel()
    let work = DispatchWorkItem { [weak self] in
      self?.copiedColorFormat = nil
      self?.needsDisplay = true
    }
    copiedColorResetWork = work
    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: work)
    needsDisplay = true
    return true
  }
  var recordRegion: ((CGRect) -> Void)?
  // Recording keeps this canvas after the first drag. A light hit-test tint lets
  // the live desktop show through without passing drags to the app underneath.
  var adjustingRecording: ((Bool) -> Void)?
  var recordingSize: CGSize?
  var lockedAspectRatio: CGFloat?
  private(set) var lockedCrop = false
  var locked: Bool { fixed || lockedCrop || !marks.isEmpty }
  var canStartScroll: Bool {
    !isEditing && textField == nil && marks.isEmpty
      && ScrollSource.supports(CGSize(width: crop.width * scale, height: crop.height * scale))
  }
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
    controls.action = { [weak self] action in
      self?.finishText()
      self?.output?(action)
    }
    controls.change = { [weak self] in self?.changeStyle() }
    controls.remove = { [weak self] in self?.removeSelected() }
    controls.toggleCurve = { [weak self] in self?.setCurved($0) }
    controls.toggleHighlightOval = { [weak self] in self?.setHighlightOval($0) }
    controls.changeHighlightOpacity = { [weak self] in self?.setHighlightOpacity($0, live: true) }
    controls.commitHighlightOpacity = { [weak self] in self?.setHighlightOpacity($0, live: false) }
    controls.toggleOCR = { [weak self] in self?.toggleOCR() }
    controls.copyOCRText = { [weak self] in self?.copyPlainText($0) }
    controls.redraw = { [weak self] in self?.needsDisplay = true }
    controls.editor = fixed
    toolbar = NSHostingView(rootView: Toolbar(c: controls))
    toolbar.sizingOptions = []
    toolbar.isHidden = true
    if !fixed { addSubview(toolbar) }
    if fixed { crop = bounds }
    NotificationCenter.default.addObserver(
      self, selector: #selector(defaultsChanged), name: UserDefaults.didChangeNotification,
      object: nil)
  }
  @objc private func defaultsChanged() {
    let next = UserDefaults.standard.bool(forKey: "loupe")
    if next != showLoupeCached {
      showLoupeCached = next
      if awaitingSelection { needsDisplay = true }
    }
  }
  private func setCursorIfNeeded(_ next: NSCursor) {
    if lastCursor !== next {
      lastCursor = next
      next.set()
    }
  }
  required init?(coder: NSCoder) { fatalError() }
  // Only retain cropped pixels and crop-local points after leaving the selection.
  // Keeping a CGImage subimage could keep the entire desktop alive with a pin.
  private func localMarks(_ items: [Mark]) -> [Mark] {
    if crop.origin == .zero { return items }
    return items.map { item in
      var m = item
      m.points = item.points.map { CGPoint(x: $0.x - crop.minX, y: $0.y - crop.minY) }
      return m
    }
  }

  func selectionImage() throws -> CGImage {
    if fixed { return source }
    if selectedWindow != nil, let windowShot { return windowShot.image }
    return try Raster.render(source, crop: crop, scale: scale, marks: [])
  }

  var previewLayers: PreviewLayers? {
    guard (!marks.isEmpty || controls.background.isActive),
      !marks.contains(where: { $0.tool == .mask }),
      let image = try? selectionImage()
    else { return nil }
    return PreviewLayers(
      image: image, scale: scale, marks: localMarks(marks),
      watermark: controls.watermark, background: controls.background)
  }

  func selectWindow(_ image: CGImage, source: ScrollSource) {
    windowShot = (image, source)
    lockedCrop = true
    crop = source.area
    showTarget(nil)
    presentSelection()
  }

  func selectFullScreen() {
    windowShot = nil
    lockedCrop = true
    crop = bounds
    showTarget(nil)
    presentSelection()
  }

  func restore(_ layers: [Mark]) {
    guard fixed, marks.isEmpty, !layers.contains(where: { $0.tool == .mask }) else { return }
    edits = EditHistory(marks: layers)
    refresh()
  }
  func attachToolbar(to container: NSView, layout: EditorLayout) {
    controls.compact = layout.annotationBar.width < EditorLayout.toolWidth
    toolbar.frame = layout.annotationBar
    toolbar.isHidden = false
    container.addSubview(toolbar)
  }
  func updateMask() {
    guard touchingStyle, controls.tool == .mask, marks.last?.tool == .mask else { return }
    let i = marks.count - 1
    prepared = nil
    cache.removeValue(forKey: marks[i].mask.seed)
    let previous = marks[i].mask
    var replacement = Mask()
    replacement.seed = previous.seed
    // Keep the confirmed padding on existing marks. A smaller default must never uncover edges.
    replacement.pad = max(previous.pad, replacement.pad)
    var next = marks
    next[i].mask = replacement
    edits.replace(next)
    invalidateOCR()
    scheduleOCRPrewarm()
    refresh()
    needsDisplay = true
  }
  func invalidateOCR() {
    ocrCacheKey = nil
    ocrRunningKey = nil
    ocrPrewarmWork?.cancel()
    ocrPrewarmWork = nil
    ocrTask?.cancel()
    ocrTask = nil
    controls.ocrResult = nil
    controls.ocrSelectedIDs.removeAll()
    controls.ocrHoveredID = nil
    controls.ocrLoading = false
  }
  private func currentOCRKey() -> String {
    let masksKey = marks.filter { $0.tool == .mask }.map {
      "\($0.mask.seed):\($0.box.minX.rounded()),\($0.box.minY.rounded()),\($0.box.width.rounded()),\($0.box.height.rounded())"
    }.joined(separator: ";")
    return "\(crop.minX.rounded()),\(crop.minY.rounded()),\(crop.width.rounded()),\(crop.height.rounded())|\(masksKey)"
  }
  func ocrInputImage() throws -> CGImage {
    guard !crop.isEmpty else { throw ShotError.render }
    let maskMarks = marks.filter { $0.tool == .mask }
    if maskMarks.isEmpty {
      if fixed { return source }
      if selectedWindow != nil, let windowShot { return windowShot.image }
      let region = crop.applying(.init(scaleX: scale, y: scale)).integral.intersection(
        CGRect(x: 0, y: 0, width: source.width, height: source.height))
      guard !region.isEmpty, let clipped = source.cropping(to: region) else {
        throw ShotError.render
      }
      return clipped
    }
    if selectedWindow != nil, let windowShot {
      return try Raster.render(
        windowShot.image, crop: CGRect(origin: .zero, size: crop.size),
        scale: scale, marks: localMarks(maskMarks))
    }
    return try Raster.render(source, crop: crop, scale: scale, marks: maskMarks)
  }
  func toggleOCR() {
    guard !crop.isEmpty, !isEditing else { return }
    finishText()
    controls.ocrPresented.toggle()
    if controls.ocrPresented {
      ensureOCRRunning()
    } else {
      controls.ocrHoveredID = nil
    }
    needsDisplay = true
  }
  func scheduleOCRPrewarm() {
    ocrPrewarmWork?.cancel()
    let work = DispatchWorkItem { [weak self] in
      Task { @MainActor in
        guard let self, self.window?.isVisible == true, !self.crop.isEmpty, !self.isEditing else {
          return
        }
        self.ensureOCRRunning()
      }
    }
    ocrPrewarmWork = work
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
  }
  private func ensureOCRRunning() {
    let key = currentOCRKey()
    if ocrCacheKey == key, controls.ocrResult != nil {
      controls.ocrLoading = false
      return
    }
    if ocrRunningKey == key, ocrTask != nil { return }
    ocrTask?.cancel()
    ocrRunningKey = key
    controls.ocrLoading = true
    controls.ocrSelectedIDs.removeAll()
    controls.ocrHoveredID = nil
    let pointSize = crop.size
    let maskMarks = marks.filter { $0.tool == .mask }
    let src = selectedWindow != nil ? (windowShot?.image ?? source) : source
    let localCrop = selectedWindow != nil ? CGRect(origin: .zero, size: crop.size) : crop
    let localMasks = selectedWindow != nil ? localMarks(maskMarks) : maskMarks
    let localScale = scale
    let isFixed = fixed
    ocrTask = Task { @MainActor [weak self] in
      do {
        // Render masked OCR input off the main thread to avoid stalling UI 150ms after redacting.
        let image: CGImage = try await Task.detached(priority: .userInitiated) {
          if localMasks.isEmpty {
            if isFixed { return src }
            return try Raster.render(src, crop: localCrop, scale: localScale, marks: [])
          }
          return try Raster.render(src, crop: localCrop, scale: localScale, marks: localMasks)
        }.value
        guard !Task.isCancelled else { return }
        let result = try await TextRecognizer.recognize(in: image, pointSize: pointSize)
        guard let self, !Task.isCancelled else { return }
        self.ocrCacheKey = key
        self.ocrRunningKey = nil
        self.controls.ocrResult = result
        self.controls.ocrLoading = false
        if self.controls.ocrPresented { self.needsDisplay = true }
      } catch {
        guard let self, !Task.isCancelled else { return }
        self.ocrRunningKey = nil
        self.controls.ocrResult = OCRResult(blocks: [])
        self.controls.ocrLoading = false
        if self.controls.ocrPresented { self.needsDisplay = true }
      }
    }
  }
  func copyPlainText(_ text: String) {
    guard !text.isEmpty else { return }
    let board: NSPasteboard
    #if DEBUG
      board = textClipboard ?? .general
    #else
      board = .general
    #endif
    board.clearContents()
    board.setString(text, forType: .string)
  }
  private func ocrBlock(at p: CGPoint) -> OCRBlock? {
    guard controls.ocrPresented, let blocks = controls.ocrResult?.blocks else { return nil }
    let local = CGPoint(x: p.x - crop.minX, y: p.y - crop.minY)
    return blocks.first { $0.rect.insetBy(dx: -3, dy: -2).contains(local) }
  }
  func choose(_ tool: Tool) {
    guard !isEditing else { return }
    finishText()
    selectObject(nil)
    if controls.tool != tool { touchingStyle = false }
    controls.tool = tool
    UserDefaults.standard.set(tool.rawValue, forKey: "tool")
    positionBar()
    window?.makeFirstResponder(self)
    needsDisplay = true
  }
  func presentSelection() {
    if fixed, UserDefaults.standard.bool(forKey: "lastTool"),
      let tool = Tool(rawValue: UserDefaults.standard.string(forKey: "tool") ?? "")
    {
      controls.tool = tool
    }
    positionBar()
    scheduleOCRPrewarm()
    needsDisplay = true
  }
  func positionBar() {
    guard !fixed, recordRegion == nil else { return }
    guard !crop.isEmpty, !isEditing else {
      toolbar.isHidden = true
      return
    }
    controls.scroll = ScrollSource.supports(
      CGSize(width: crop.width * scale, height: crop.height * scale))
    var available = bounds
    if let screen = window?.screen, screen.frame == window?.frame {
      let visible = screen.visibleFrame
      available = CGRect(
        x: visible.minX - screen.frame.minX, y: screen.frame.maxY - visible.maxY,
        width: visible.width, height: visible.height
      ).intersection(bounds)
    }
    controls.compact = available.width < EditorLayout.toolWidth
    let anchorCrop =
      lockedCrop ? SelectionOverlay.lockedMatteOuterRect(opening: crop, bounds: bounds) : crop
    let layout = SelectionLayout(
      crop: anchorCrop, bounds: available,
      expanded: controls.showsAttributes, flipped: flipBar)
    toolbar.frame = layout.tools
    toolbar.isHidden = false
    needsDisplay = true
  }
  func refresh() {
    controls.hasMarks = !marks.isEmpty
    controls.undo = edits.canUndo
    controls.redo = edits.canRedo
    controls.masks = marks.filter { $0.tool == .mask }.count
    positionBar()
    scheduleOCRPrewarm()
    needsDisplay = true
  }
  func history(_ redo: Bool) {
    guard !isEditing else { return }
    finishText()
    touchingStyle = false
    prepared = nil
    edits.travel(redo: redo)
    cache.removeAll()
    invalidateOCR()
    scheduleOCRPrewarm()
    selectObject(nil)
    refresh()
  }
  func commit(_ m: Mark) {
    if m.tool == .mask {
      prepared = nil
      invalidateOCR()
      scheduleOCRPrewarm()
    }
    touchingStyle = m.tool == .mask
    edits.replace(marks + [m])
    selectObject(m.tool == .mask ? nil : marks.count - 1)
  }
  private func selectObject(_ i: Int?) {
    selected = i
    controls.selection = selection?.tool
    if let m = selection {
      controls.weight = Int(m.width)
      controls.size = Int(m.fontSize.rounded())
      controls.color = controls.inks.firstIndex(of: m.color) ?? 0
      if m.tool == .arrow || m.tool == .line {
        controls.curved = m.curved
      }
      if m.tool == .highlight {
        controls.highlightOval = m.highlightOval
        controls.highlightOpacity = Double(m.highlightOpacity)
      }
    } else {
      controls.loadDefaults()
    }
    refresh()
  }
  private func setCurved(_ curved: Bool) {
    controls.curved = curved
    controls.persist()
    guard var m = selection, m.tool == .arrow || m.tool == .line else { return }
    guard m.curved != curved else { return }
    m.curved = curved
    if let first = m.points.first, let last = m.points.last {
      m.points = curved ? Mark.curvedInitialPoints(from: first, to: last) : [first, last]
    }
    replaceSelected(m)
  }
  private func setHighlightOval(_ oval: Bool) {
    controls.highlightOval = oval
    controls.persist()
    guard var m = selection, m.tool == .highlight else { return }
    guard m.highlightOval != oval else { return }
    m.highlightOval = oval
    replaceSelected(m)
  }
  private func setHighlightOpacity(_ opacity: Double, live: Bool = false) {
    let clamped = min(0.85, max(0.15, opacity))
    controls.highlightOpacity = clamped
    guard marks.contains(where: { $0.tool == .highlight }) else {
      if !live { controls.persist() }
      return
    }
    var next = marks
    for i in next.indices where next[i].tool == .highlight {
      next[i].highlightOpacity = CGFloat(clamped)
    }
    if live {
      // Avoid flooding undo history and UserDefaults during live slider drags.
      if highlightDragStartMarks == nil {
        highlightDragStartMarks = marks
      }
      edits.previewInPlace(next)
      needsDisplay = true
    } else {
      let start = highlightDragStartMarks
      highlightDragStartMarks = nil
      controls.persist()
      if let start {
        edits.commitPreview(from: start, to: next)
      } else {
        edits.replace(next)
      }
      refresh()
    }
  }
  private func replaceSelected(_ mark: Mark) {
    guard let i = selected, selection != nil, marks[i].tool != .mask else { return }
    var next = marks
    next[i] = mark
    edits.replace(next)
    refresh()
  }
  private func changeStyle() {
    guard var m = selection else {
      controls.persist()
      return
    }
    m.color = controls.inks[controls.color]
    m.width = CGFloat(controls.weight)
    m.fontSize = CGFloat(controls.size)
    replaceSelected(m)
  }
  private func removeSelected() {
    guard let i = selected, selection != nil, marks[i].tool != .mask, !isEditing else { return }
    var next = marks
    next.remove(at: i)
    edits.replace(next)
    selectObject(nil)
  }
  func result() throws -> SafeImage {
    guard abs(bounds.width * scale - CGFloat(source.width)) < 0.01,
      abs(bounds.height * scale - CGFloat(source.height)) < 0.01,
      !isEditing, textField == nil, !crop.isEmpty
    else { throw ShotError.render }
    if selectedWindow != nil, let windowShot {
      return try SafeImage(
        source: windowShot.image, crop: CGRect(origin: .zero, size: crop.size),
        scale: scale, marks: localMarks(marks), watermark: controls.watermark,
        background: controls.background)
    }
    return try SafeImage(
      source: source, crop: crop, scale: scale, marks: marks, watermark: controls.watermark,
      background: controls.background)
  }
  func zoomTo(_ factor: CGFloat) {
    guard let scroller = enclosingScrollView else { return }
    if let onZoomRequest {
      if factor == 0 {
        onZoomRequest(nil)
      } else {
        let target = factor == 1 ? scale / (window?.backingScaleFactor ?? 2) : zoom * factor
        onZoomRequest(target)
      }
      return
    }
    let fit = (scroller.contentSize.width - 24) / bounds.width
    let m =
      factor == 0 ? fit : factor == 1 ? scale / (window?.backingScaleFactor ?? 2) : zoom * factor
    scroller.magnification = max(scroller.minMagnification, min(scroller.maxMagnification, m))
    window?.makeFirstResponder(self)
  }
  private func input(_ m: Mark, index: Int? = nil) {
    let f = NSTextField(string: m.text)
    f.placeholderString = tr("输入文字", "Enter text")
    f.font = .systemFont(ofSize: m.fontSize, weight: .semibold)
    f.usesSingleLineMode = true
    f.cell?.isScrollable = true
    f.focusRingType = .none
    let size = CGSize(width: min(320, crop.width), height: m.fontSize + 14)
    f.frame = CGRect(
      x: min(crop.maxX - size.width, m.points[0].x), y: min(crop.maxY - size.height, m.points[0].y),
      width: size.width, height: size.height)
    f.delegate = self
    editingText = m
    textIndex = index
    textField = f
    addSubview(f)
    window?.makeFirstResponder(f)
    f.currentEditor()?.selectAll(nil)
  }
  func finishText(cancel: Bool = false) {
    guard let f = textField, var m = editingText else { return }
    m.text = f.stringValue
    if let editor = f.currentEditor() { m.text = editor.string }
    textField = nil
    editingText = nil
    f.delegate = nil
    f.removeFromSuperview()
    window?.makeFirstResponder(self)
    if !cancel && !m.text.isEmpty {
      if let i = textIndex, marks.indices.contains(i) {
        var next = marks
        next[i] = m
        edits.replace(next)
        refresh()
      } else {
        commit(m)
      }
    }
    textIndex = nil
  }
  override func draw(_ dirtyRect: NSRect) {
    guard let c = NSGraphicsContext.current?.cgContext else { return }
    guard abs(bounds.width * scale - CGFloat(source.width)) < 0.01,
      abs(bounds.height * scale - CGFloat(source.height)) < 0.01
    else {
      NSColor.black.setFill()
      bounds.fill()
      badge(tr("显示尺寸已改变，请按 Esc 重新截图", "Display size changed. Press Esc and capture again."), at: CGPoint(x: 20, y: 52))
      return
    }
    c.interpolationQuality = fixed ? .high : .none
    if adjustingRecording != nil {
      c.clear(dirtyRect)
      c.setFillColor(NSColor.black.withAlphaComponent(0.035).cgColor)
      c.fill(crop)
    } else {
      drawImage(source, bounds, c)
    }
    if !fixed {
      SelectionOverlay.dim(
        in: c, bounds: bounds, opening: crop.isEmpty ? hoverTarget?.rect ?? .zero : crop)
      if crop.isEmpty, let target = hoverTarget {
        let r = target.rect.intersection(bounds)
        if target.id != kCGNullWindowID {
          c.setFillColor(brandNS.withAlphaComponent(0.055).cgColor)
          c.fill(r)
        }
        c.setStrokeColor(NSColor.white.withAlphaComponent(0.9).cgColor)
        c.setLineWidth(1)
        c.stroke(r.insetBy(dx: 0.5, dy: 0.5))
        c.setStrokeColor(brandNS.cgColor)
        c.setLineWidth(2.5)
        c.stroke(r.insetBy(dx: 2.25, dy: 2.25))
      }
    }
    if !crop.isEmpty {
      c.saveGState()
      c.clip(to: crop)
      let isolated = selectedWindow == nil ? nil : windowShot?.image
      if let isolated {
        c.setFillColor(NSColor.windowBackgroundColor.cgColor)
        c.fill(crop)
        drawImage(isolated, crop, c)
      }
      var all = marks
      if let moving, let selected { all[selected] = moving }
      if let draft { all.append(draft) }
      Mark.paintHighlights(all, in: c, bounds: crop)
      for m in all where m.tool != .mask && m.tool != .highlight { m.paint(c) }
      let patches: [MaskPatch]
      let target = isolated == nil ? crop : CGRect(origin: .zero, size: crop.size)
      let region = target.applying(.init(scaleX: scale, y: scale)).integral
      if draft?.tool != .mask, let prepared {
        patches = prepared
      } else if draft?.tool == .mask, let draftMask = draft, let prepared {
        // Only compute the single live draft mask instead of re-synthesizing every committed mask.
        let draftPrepared = MaskPatch.prepare(
          isolated == nil ? [draftMask] : localMarks([draftMask]),
          source: isolated ?? source, scale: scale, region: region)
        patches = prepared + draftPrepared
      } else {
        patches = MaskPatch.prepare(
          isolated == nil ? all : localMarks(all),
          source: isolated ?? source, scale: scale, region: region)
        if draft?.tool != .mask { prepared = patches }
      }
      for patch in patches {
        let a = patch.area
        if a.isEmpty { continue }
        var box = a.applying(.init(scaleX: 1 / scale, y: 1 / scale))
        if isolated != nil { box = box.offsetBy(dx: crop.minX, dy: crop.minY) }
        if !dirtyRect.intersects(box) { continue }
        let entry = cache[patch.mask.seed]
        var image = entry?.patch == patch ? entry?.image : nil
        if image == nil {
          do {
            let r = try Raster(Int(a.width), Int(a.height))
            try r.cover(CGRect(origin: .zero, size: a.size), patch.mask, tones: patch.tones)
            image = try r.image()
            if let image, draft?.tool != .mask && a.width * a.height < 8_000_000 {
              if cache.count >= 24 { cache.removeAll(keepingCapacity: true) }
              cache[patch.mask.seed] = (patch, image)
            }
          } catch {
            c.setFillColor(NSColor.black.cgColor)
            c.fill(box)
          }
        }
        if let image = image { drawImage(image, box, c) }
      }
      try? controls.watermark.draw(in: c, bounds: crop)
      if controls.ocrPresented, let blocks = controls.ocrResult?.blocks {
        c.saveGState()
        for block in blocks {
          let r = block.rect.offsetBy(dx: crop.minX, dy: crop.minY).insetBy(dx: -2, dy: -1)
          let path = CGPath(roundedRect: r, cornerWidth: 4, cornerHeight: 4, transform: nil)
          let isSelected = controls.ocrSelectedIDs.contains(block.id)
          let isHovered = controls.ocrHoveredID == block.id
          if isSelected {
            c.setFillColor(NSColor.systemGreen.withAlphaComponent(0.20).cgColor)
            c.setStrokeColor(NSColor.systemGreen.withAlphaComponent(0.85).cgColor)
            c.setLineWidth(1.5 / zoom)
          } else if isHovered {
            c.setFillColor(brandNS.withAlphaComponent(0.22).cgColor)
            c.setStrokeColor(brandNS.cgColor)
            c.setLineWidth(1.75 / zoom)
          } else {
            c.setFillColor(brandNS.withAlphaComponent(0.08).cgColor)
            c.setStrokeColor(brandNS.withAlphaComponent(0.45).cgColor)
            c.setLineWidth(1 / zoom)
          }
          c.addPath(path)
          c.drawPath(using: .fillStroke)
        }
        c.restoreGState()
      }
      c.restoreGState()
      if let m = selection {
        c.saveGState()
        c.setStrokeColor(brandNS.cgColor)
        c.setLineWidth(1 / zoom)
        let isCurvedStroke = (m.tool == .arrow || m.tool == .line) && m.curved && m.points.count >= 3
        if isCurvedStroke {
          c.saveGState()
          c.setStrokeColor(brandNS.withAlphaComponent(0.55).cgColor)
          c.setLineDash(phase: 0, lengths: [3 / zoom, 3 / zoom])
          c.addLines(between: m.sampledCurvePoints)
          c.strokePath()
          c.restoreGState()
        } else if m.tool == .highlight && m.highlightOval {
          c.strokeEllipse(in: m.extent.insetBy(dx: -3 / zoom, dy: -3 / zoom))
        } else {
          c.stroke(m.extent.insetBy(dx: -3 / zoom, dy: -3 / zoom))
        }
        let primaryCount = m.primaryGripCount
        for (idx, p) in m.grips.enumerated() {
          let isSecondary = idx >= primaryCount
          let radius = (isSecondary ? 2.6 : 3.5) / zoom
          let r = CGRect(x: p.x - radius, y: p.y - radius, width: radius * 2, height: radius * 2)
          c.setFillColor(
            isSecondary ? brandNS.withAlphaComponent(0.32).cgColor : NSColor.white.cgColor)
          c.fillEllipse(in: r)
          c.setStrokeColor(
            isSecondary ? brandNS.withAlphaComponent(0.85).cgColor : brandNS.cgColor)
          c.strokeEllipse(in: r)
        }
        c.restoreGState()
      }
      if !fixed {
        if lockedCrop {
          SelectionOverlay.lockedMatte(in: c, opening: crop, bounds: bounds)
        } else {
          SelectionOverlay.outline(in: c, opening: crop)
          if !locked && controls.tool == .select {
            for p in handles {
              c.setFillColor(NSColor.white.cgColor)
              let circle = CGRect(x: p.x - 4, y: p.y - 4, width: 8, height: 8)
              c.fillEllipse(in: circle)
              c.setStrokeColor(brandNS.cgColor)
              c.strokeEllipse(in: circle)
            }
          }
        }
        let r =
          recordingSize.flatMap { isEditing ? nil : CGRect(origin: .zero, size: $0) }
          ?? crop.applying(.init(scaleX: scale, y: scale)).integral
        let info =
          "\(Int(r.width)) × \(Int(r.height)) px"
          + (controls.masks > 0 ? tr("   ·   已遮挡 \(controls.masks) 处", "   ·   \(controls.masks) redacted") : "")
        let badgeOrigin: CGPoint
        if lockedCrop {
          let frameBox = SelectionOverlay.lockedMatteOuterRect(opening: crop, bounds: bounds)
          if crop == bounds {
            badgeOrigin = CGPoint(x: bounds.minX + 14, y: bounds.minY + 14)
          } else {
            badgeOrigin = CGPoint(
              x: frameBox.minX, y: frameBox.minY > 34 ? frameBox.minY - 32 : crop.minY + 10)
          }
        } else {
          badgeOrigin = CGPoint(x: crop.minX, y: crop.minY > 34 ? crop.minY - 32 : crop.minY + 7)
        }
        badge(info, at: badgeOrigin)
      }
    } else if !fixed, cursor != nil {
      let message: String
      if let target = hoverTarget {
        if recordRegion != nil {
          if target.id == kCGNullWindowID {
            message = tr("全屏   ·   单击录制全屏    拖动框选区域    Tab 切换    Esc 取消", "Full Screen   ·   Click to record display    Drag for area    Tab to switch    Esc to cancel")
          } else {
            message = tr("\(target.name)   ·   单击录制窗口    拖动框选区域    Tab 切换    Esc 取消", "\(target.name)   ·   Click to record window    Drag for area    Tab to switch    Esc to cancel")
          }
        } else if wantLong {
          if target.id == kCGNullWindowID {
            message = tr("全屏   ·   单击滚动长截图    拖动框选区域    Tab 切换    Esc 取消", "Full Screen   ·   Click for scrolling capture    Drag for area    Tab to switch    Esc to cancel")
          } else {
            message = tr("\(target.name)   ·   单击滚动长截图    拖动框选区域    Tab 切换    Esc 取消", "\(target.name)   ·   Click for scrolling capture    Drag for area    Tab to switch    Esc to cancel")
          }
        } else if target.id == kCGNullWindowID {
          message = tr("全屏   ·   单击截取全屏    拖动框选区域    Tab 切换    Esc 取消", "Full Screen   ·   Click for full screen    Drag for area    Tab to switch    Esc to cancel")
        } else {
          message = tr("\(target.name)   ·   单击截取窗口    拖动框选    Tab 切换    Esc 取消", "\(target.name)   ·   Click for window    Drag for area    Tab to switch    Esc to cancel")
        }
      } else if recordRegion != nil {
        message = tr("拖动选择录屏区域    松开后可调整    Esc 取消", "Drag to select a recording area    Release to adjust    Esc to cancel")
      } else if wantLong {
        message = tr("拖动框选滚动区域    Esc 取消", "Drag to select scrolling area    Esc to cancel")
      } else {
        message =
          windowTargets.isEmpty
          ? tr("拖动框选    松开后可标注或截长图    Esc 退出", "Drag to select    Release to annotate or scroll    Esc to exit")
          : tr("悬停选择窗口    拖动框选    Esc 退出", "Hover for window    Drag for area    Esc to exit")
      }
      let font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
      let width = (message as NSString).size(withAttributes: [.font: font]).width + 20
      badge(message, at: CGPoint(x: bounds.midX - width / 2, y: 42))
    }
    let showsAimingGuide =
      (crop.isEmpty || drag == -2 || drag >= 0) && !fixed && adjustingRecording == nil
    if showsAimingGuide, let cursor, (containsPointer(cursor) || drag == -2 || drag >= 0) {
      let sample = PixelColorSample.sample(from: source, point: cursor, scale: scale)
      let showLoupe = showLoupeCached
      ColorLoupe.drawCrosshair(
        at: cursor, in: bounds, context: c,
        coordinateText: showLoupe ? nil : sample?.coordinateString)
      if showLoupe, let sample {
        ColorLoupe.drawCard(
          at: cursor, in: bounds, source: source, scale: scale, sample: sample,
          showShortcuts: crop.isEmpty && recordRegion == nil,
          copiedFormat: copiedColorFormat, context: c, drawImage: drawImage)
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
  func badgeFrame(_ preferred: CGRect) -> CGRect {
    guard !fixed, !toolbar.isHidden else { return preferred }
    let bar = toolbar.frame
    func clear(_ r: CGRect) -> Bool { bounds.contains(r) && !r.intersects(bar) }
    if clear(preferred) { return preferred }
    let gap: CGFloat = 7
    let positions = [
      crop.maxY + gap, bar.minY - preferred.height - gap, bar.maxY + gap,
      crop.minY + gap, crop.maxY - preferred.height - gap,
    ]
    for y in positions {
      let candidate = preferred.offsetBy(dx: 0, dy: y - preferred.minY)
      if clear(candidate) { return candidate }
    }
    return preferred
  }
  func badge(_ s: String, at p: CGPoint) {
    let attrs: [NSAttributedString.Key: Any] = [
      .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium),
      .foregroundColor: NSColor.white,
    ]
    let w = (s as NSString).size(withAttributes: attrs).width + 20
    let rect = badgeFrame(
      CGRect(x: max(2, min(bounds.width - w - 2, p.x)), y: p.y, width: w, height: 25))
    NSColor.black.withAlphaComponent(0.78).setFill()
    NSBezierPath(roundedRect: rect, xRadius: 9, yRadius: 9).fill()
    (s as NSString).draw(at: CGPoint(x: rect.minX + 10, y: rect.minY + 5), withAttributes: attrs)
  }
  func point(_ e: NSEvent) -> CGPoint { convert(e.locationInWindow, from: nil) }
  func loupeCardFrame(at p: CGPoint) -> CGRect {
    ColorLoupe.cardFrame(at: p, in: bounds)
  }
  private func invalidateLoupe(_ p: CGPoint?) {
    if !fixed, p != nil, crop.isEmpty || drag == -2 || drag >= 0 {
      needsDisplay = true
    }
  }
  override func mouseEntered(with event: NSEvent) {
    if fixed || crop.isEmpty, !isEditing { mouseMoved(with: event) }
  }
  override func mouseExited(with event: NSEvent) {
    if fixed { NSCursor.arrow.set() }
    if !fixed && crop.isEmpty && !isEditing {
      clearPointer()
    } else {
      hoverLocation = nil
      invalidateLoupe(cursor)
      cursor = nil
    }
  }
  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    for area in trackingAreas { removeTrackingArea(area) }
    addTrackingArea(
      NSTrackingArea(
        rect: .zero, options: [.inVisibleRect, .activeAlways, .mouseMoved, .mouseEnteredAndExited],
        owner: self))
  }
  private func grip(at p: CGPoint) -> Int? {
    selection?.grips.firstIndex { hypot($0.x - p.x, $0.y - p.y) <= 8 / zoom }
  }
  private func object(at p: CGPoint) -> Int? {
    let order = marks.indices.reversed()
    if let stroke = order.first(where: { marks[$0].tool != .highlight && marks[$0].hit(p, slop: 5 / zoom) }) {
      return stroke
    }
    if let focus = order.first(where: { marks[$0].tool == .highlight && marks[$0].hit(p, slop: 5 / zoom) }) {
      return focus
    }
    return order.first { index in
      let m = marks[index]
      guard controls.tool == .select || controls.tool == m.tool || selected == index else {
        return false
      }
      if m.tool == .rect { return m.box.contains(p) }
      return m.tool == .oval && CGPath(ellipseIn: m.box, transform: nil).contains(p)
    }
  }
  private func cropHandle(at point: CGPoint) -> Int? {
    guard !locked, !crop.isEmpty, !space, controls.tool == .select else { return nil }
    // Leave a movable center even for small selections.
    let grabX = min(7, crop.width / 4)
    let grabY = min(7, crop.height / 4)
    guard crop.insetBy(dx: -7, dy: -7).contains(point) else { return nil }
    let left = point.x <= crop.minX + grabX
    let right = point.x >= crop.maxX - grabX
    if point.y <= crop.minY + grabY { return left ? 0 : right ? 2 : 1 }
    if point.y >= crop.maxY - grabY { return left ? 6 : right ? 4 : 5 }
    if left { return 7 }
    if right { return 3 }
    return nil
  }

  private var canDragEditor: Bool { fixed && (space || controls.tool == .select) }
  private func canSelect(_ event: NSEvent) -> Bool {
    !space && !marks.isEmpty && controls.tool != .mask && !event.modifierFlags.contains(.option)
  }
  override func mouseMoved(with e: NSEvent) {
    let cursor = point(e)
    if crop.isEmpty && !fixed && !isEditing {
      if !containsPointer(cursor) {
        clearPointer()
        if let win = window {
          routeOutsidePointer?(win.convertPoint(toScreen: e.locationInWindow))
        }
        return
      }
      activatePointer?()
      invalidateLoupe(self.cursor)
      self.cursor = cursor
      if window?.isKeyWindow == false {
        window?.makeKey()
        window?.makeFirstResponder(self)
      }
      trackWindow(at: cursor)
      setCursorIfNeeded(.crosshair)
      invalidateLoupe(cursor)
      return
    }
    invalidateLoupe(self.cursor)
    self.cursor = containsPointer(cursor) ? cursor : nil
    if crop.isEmpty {
      trackWindow(at: cursor)
      setCursorIfNeeded(.crosshair)
      invalidateLoupe(self.cursor)
    } else if controls.ocrPresented, let hit = ocrBlock(at: cursor) {
      if controls.ocrHoveredID != hit.id {
        controls.ocrHoveredID = hit.id
        needsDisplay = true
      }
      setCursorIfNeeded(.pointingHand)
    } else {
      if controls.ocrHoveredID != nil {
        controls.ocrHoveredID = nil
        needsDisplay = true
      }
      if canSelect(e), grip(at: cursor) != nil {
        setCursorIfNeeded(.crosshair)
      } else if canDragEditor || (canSelect(e) && object(at: cursor) != nil) {
        setCursorIfNeeded(.openHand)
      } else if let i = cropHandle(at: cursor) {
        if i == 1 || i == 5 {
          setCursorIfNeeded(.resizeUpDown)
        } else if i == 3 || i == 7 {
          setCursorIfNeeded(.resizeLeftRight)
        } else {
          setCursorIfNeeded(.crosshair)
        }
      } else if !locked && crop.contains(cursor) && (space || controls.tool == .select) {
        setCursorIfNeeded(.openHand)
      } else if controls.tool != .select && crop.contains(cursor) {
        setCursorIfNeeded(.crosshair)
      } else {
        setCursorIfNeeded(.arrow)
      }
    }
  }
  override func rightMouseDown(with e: NSEvent) {
    if !fixed && crop.isEmpty { output?(.cancel) } else { super.rightMouseDown(with: e) }
  }
  override func mouseDown(with e: NSEvent) {
    finishText()
    window?.makeKey()
    window?.makeFirstResponder(self)
    anchor = point(e)
    if !fixed && containsPointer(anchor) { activatePointer?() }
    if crop.isEmpty, !windowTargets.isEmpty {
      trackWindow(at: anchor)
      pendingWindow = hoverTarget?.id
    } else {
      pendingWindow = nil
    }
    cursor = anchor
    old = crop
    if controls.ocrPresented, let block = ocrBlock(at: anchor) {
      let multi = e.modifierFlags.contains(.command) || e.modifierFlags.contains(.shift)
      if multi {
        if controls.ocrSelectedIDs.contains(block.id) {
          controls.ocrSelectedIDs.remove(block.id)
        } else {
          controls.ocrSelectedIDs.insert(block.id)
        }
        let text = controls.ocrResult?.formattedText(selectedIDs: controls.ocrSelectedIDs) ?? ""
        if !text.isEmpty { copyPlainText(text) }
      } else {
        controls.ocrSelectedIDs = [block.id]
        copyPlainText(block.text)
      }
      needsDisplay = true
      return
    }
    if canSelect(e) {
      let grip = grip(at: anchor)
      let hit = grip == nil ? object(at: anchor) : selected
      selectObject(hit)
      if let i = hit {
        if e.clickCount == 2 && marks[i].tool == .text {
          input(marks[i], index: i)
          return
        }
        NSCursor.closedHand.set()
        manipulation = (i, grip, marks[i])
        return
      }
    }
    // Marks and their handles take priority unless Space is held.
    if canDragEditor {
      if isWindowedStudio, let scroller = enclosingScrollView {
        let clip = scroller.contentView
        panAnchor = (e.locationInWindow, clip.bounds.origin)
        setCursorIfNeeded(.closedHand)
      } else {
        space = false
        window?.performDrag(with: e)
      }
      return
    }
    if !crop.isEmpty, crop.contains(anchor), controls.tool != .select, !space {
      if selected != nil { selectObject(nil) }
      let t = controls.tool
      var mark = Mark(
        tool: t, points: [anchor], width: CGFloat(controls.weight),
        color: controls.inks[controls.color], fontSize: CGFloat(controls.size))
      if t == .highlight {
        mark.highlightOval = controls.highlightOval
        mark.highlightOpacity = CGFloat(controls.highlightOpacity)
      }
      if t == .text {
        input(mark)
      } else if t == .number {
        mark.text = String(
          (marks.filter { $0.tool == .number }.compactMap { Int($0.text) }.max() ?? 0) + 1)
        commit(mark)
      } else {
        draft = mark
      }
      return
    }
    guard !locked else { return }
    if let i = cropHandle(at: anchor) {
      drag = i
    } else if crop.contains(anchor) {
      drag = -1
    } else {
      drag = -2
      crop = .zero
    }
    toolbar.isHidden = true
    adjustingRecording?(true)
    if drag == -1 { NSCursor.closedHand.set() }
    if drag == -2 { flipBar = false }
    needsDisplay = true
  }
  func moved(_ r: CGRect, dx: CGFloat, dy: CGFloat) -> CGRect {
    r.offsetBy(
      dx: max(-r.minX, min(bounds.maxX - r.maxX, dx)),
      dy: max(-r.minY, min(bounds.maxY - r.maxY, dy)))
  }
  override func mouseDragged(with e: NSEvent) {
    if let pan = panAnchor, let scroller = enclosingScrollView {
      let clip = scroller.contentView
      let dx = e.locationInWindow.x - pan.windowPoint.x
      let dy = e.locationInWindow.y - pan.windowPoint.y
      let scale = max(0.01, scroller.magnification)
      let proposed = CGPoint(x: pan.scrollOrigin.x - dx / scale, y: pan.scrollOrigin.y + dy / scale)
      clip.scroll(to: clip.constrainBoundsRect(CGRect(origin: proposed, size: clip.bounds.size)).origin)
      scroller.reflectScrolledClipView(clip)
      return
    }
    updateDrag(to: point(e))
  }
  private func updateDrag(to location: CGPoint) {
    let p = CGPoint(
      x: max(0, min(location.x, bounds.width)), y: max(0, min(location.y, bounds.height)))
    if pendingWindow != nil {
      // A few points of hand motion still count as a click. Once dragging,
      // returning to the anchor must never turn the gesture into a window capture.
      guard hypot(location.x - anchor.x, location.y - anchor.y) >= 4 else { return }
      pendingWindow = nil
      showTarget(nil)
      broadcastHover?(nil)
    }
    cursor = p
    defer { needsDisplay = true }
    let clamped = CGPoint(
      x: max(crop.minX, min(crop.maxX, p.x)), y: max(crop.minY, min(crop.maxY, p.y)))
    if let edit = manipulation {
      if let grip = edit.grip {
        moving = edit.original.adjusted(grip, to: clamped)
      } else {
        moving = edit.original.moved(dx: p.x - anchor.x, dy: p.y - anchor.y, within: crop)
      }
      return
    }
    if var m = draft {
      if m.tool == .pen {
        if m.points.last != clamped { m.points.append(clamped) }
      } else {
        m.points = [anchor, clamped]
      }
      draft = m
      return
    }
    if drag == -2, let start = translationStart {
      crop = moved(start.selection, dx: p.x - start.pointer.x, dy: p.y - start.pointer.y)
      anchor = CGPoint(
        x: start.anchor.x + crop.minX - start.selection.minX,
        y: start.anchor.y + crop.minY - start.selection.minY)
      return
    }
    if drag == -1 {
      crop = moved(old, dx: p.x - anchor.x, dy: p.y - anchor.y)
    } else if drag == -2 {
      var rect =
        CGRect(x: anchor.x, y: anchor.y, width: p.x - anchor.x, height: p.y - anchor.y).standardized
      if let ratio = lockedAspectRatio, ratio > 0 {
        let maxW = p.x >= anchor.x ? bounds.maxX - anchor.x : anchor.x - bounds.minX
        let maxH = p.y >= anchor.y ? bounds.maxY - anchor.y : anchor.y - bounds.minY
        var w = max(rect.width, rect.height * ratio)
        var h = w / ratio
        if w > maxW { w = maxW; h = w / ratio }
        if h > maxH { h = maxH; w = h * ratio }
        let x = p.x >= anchor.x ? anchor.x : anchor.x - w
        let y = p.y >= anchor.y ? anchor.y : anchor.y - h
        rect = CGRect(x: x, y: y, width: w, height: h)
      }
      crop = rect
    } else if drag >= 0 {
      let x1 = [0, 6, 7].contains(drag) ? p.x : old.minX
      let x2 = [2, 3, 4].contains(drag) ? p.x : old.maxX
      let y1 = [0, 1, 2].contains(drag) ? p.y : old.minY
      let y2 = [4, 5, 6].contains(drag) ? p.y : old.maxY
      var rect = CGRect(x: x1, y: y1, width: x2 - x1, height: y2 - y1).standardized
      if let ratio = lockedAspectRatio, ratio > 0 {
        let verticalEdge = drag == 1 || drag == 5
        var w: CGFloat
        var h: CGFloat
        let nx: CGFloat
        let ny: CGFloat
        if verticalEdge {
          let maxH = drag == 1 ? old.maxY - bounds.minY : bounds.maxY - old.minY
          let maxW = 2 * min(old.midX - bounds.minX, bounds.maxX - old.midX)
          h = min(maxH, max(10, rect.height))
          w = h * ratio
          if w > maxW { w = maxW; h = w / ratio }
          nx = old.midX - w / 2
          ny = drag == 1 ? old.maxY - h : old.minY
        } else {
          let fixedRight = [0, 6, 7].contains(drag)
          let fixedBottom = [0, 1, 2].contains(drag)
          let maxW = fixedRight ? old.maxX - bounds.minX : bounds.maxX - old.minX
          let maxH = fixedBottom ? old.maxY - bounds.minY : bounds.maxY - old.minY
          w = min(maxW, max(10, rect.width))
          h = w / ratio
          if h > maxH { h = maxH; w = h * ratio }
          nx = fixedRight ? old.maxX - w : old.minX
          ny = fixedBottom ? old.maxY - h : old.minY
        }
        rect = CGRect(x: nx, y: ny, width: w, height: h)
      }
      crop = rect
    }
  }
  override func mouseUp(with e: NSEvent) {
    if panAnchor != nil {
      panAnchor = nil
      setCursorIfNeeded(canDragEditor ? .openHand : .arrow)
      return
    }
    // A fast drag may end beyond the last delivered mouseDragged event.
    // Include that last physical point in the redaction and in its preview.
    if isEditing && cursor != point(e) { updateDrag(to: point(e)) }
    translationStart = nil
    if let pendingWindow {
      self.pendingWindow = nil
      drag = -3
      pickWindow?(pendingWindow)
      return
    }
    if manipulation != nil {
      NSCursor.openHand.set()
      manipulation = nil
      if let m = moving {
        moving = nil
        replaceSelected(m)
        selectObject(selected)
      }
      return
    }
    if var m = draft {
      draft = nil
      if m.points.count > 1 && (m.tool != .mask || !m.box.isEmpty) {
        if (m.tool == .arrow || m.tool == .line), controls.curved, m.points.count == 2 {
          m.curved = true
          m.points = Mark.curvedInitialPoints(from: m.points[0], to: m.points[1])
        }
        commit(m)
      } else if m.tool == .mask {
        NSSound.beep()
      }
      needsDisplay = true
      return
    }
    guard drag != -3 else { return }
    if drag == -1 { NSCursor.openHand.set() }
    drag = -3
    let adjustment = adjustingRecording
    defer { adjustment?(false) }
    if crop.width < 5 || crop.height < 5 {
      crop = old
      if !crop.isEmpty { positionBar() }
      needsDisplay = true
      return
    }
    crop = crop.applying(.init(scaleX: scale, y: scale)).integral.applying(
      .init(scaleX: 1 / scale, y: 1 / scale)
    ).intersection(bounds)
    // A click or rejected drag must leave all displays selectable. Only hand
    // off the chosen panel once its mode accepts the completed rectangle.
    if (recordRegion != nil && (try? CaptureTarget.dimensions(crop.size, scale: scale)) == nil)
      || (wantLong && !canStartScroll)
    {
      crop = old
      needsDisplay = true
      NSSound.beep()
      return
    }
    if old.isEmpty { commitScreen?() }
    if crop != old {
      edits.resetCrop()
      controls.redo = edits.canRedo
      prepared = nil
      invalidateOCR()
      if selectedWindow == nil { windowShot = nil }
    }
    if let recordRegion {
      recordRegion(crop)
      needsDisplay = true
      return
    }
    if wantLong {
      output?(.scroll)
    } else if completeOnRelease {
      output?(.capture)
    } else {
      presentSelection()
    }
  }
  func nudgeRecording(key: UInt16, large: Bool) {
    guard let recordRegion, !crop.isEmpty, !isEditing else { return }
    let step = CGFloat(large ? 10 : 1) / scale
    crop = moved(
      crop, dx: key == 123 ? -step : key == 124 ? step : 0,
      dy: key == 125 ? step : key == 126 ? -step : 0)
    recordRegion(crop)
    needsDisplay = true
  }

  override func performKeyEquivalent(with e: NSEvent) -> Bool {
    guard textField == nil, e.modifierFlags.contains(.command),
      let k = e.charactersIgnoringModifiers?.lowercased(),
      ["c", "z", "s", "p", "e", "-", "+", "=", "0", "1"].contains(k)
    else { return super.performKeyEquivalent(with: e) }
    keyDown(with: e)
    return true
  }
  override func keyUp(with e: NSEvent) {
    if e.keyCode == 49 {
      space = false
      translationStart = nil
    }
  }
  override func keyDown(with e: NSEvent) {
    let k = e.charactersIgnoringModifiers?.lowercased() ?? ""
    if e.keyCode == 49, drag == -2, let cursor {
      if !e.isARepeat && !crop.isEmpty { translationStart = (cursor, anchor, crop) }
      return
    }
    if crop.isEmpty, !isEditing, !windowTargets.isEmpty {
      if e.keyCode == 48, let p = hoverLocation {
        trackWindow(at: p, cycle: true)
        return
      }
      if e.keyCode == 36 || e.keyCode == 76, let target = hoverTarget {
        pickWindow?(target.id)
        return
      }
    }
    if e.keyCode == 48 && !fixed && !crop.isEmpty {
      flipBar.toggle()
      positionBar()
      return
    }
    if e.keyCode == 53 {
      if controls.ocrPresented {
        controls.ocrPresented = false
        controls.ocrHoveredID = nil
        needsDisplay = true
      } else if manipulation != nil || selected != nil {
        moving = nil
        manipulation = nil
        selectObject(nil)
      } else if draft != nil {
        draft = nil
        needsDisplay = true
      } else {
        output?(.cancel)
      }
      return
    }
    if recordRegion != nil { return }
    let hasControlMods = !e.modifierFlags.intersection([.command, .control, .option]).isEmpty
    if crop.isEmpty && !fixed && !isEditing && !hasControlMods {
      if (k == "r" || e.keyCode == 15), copyHoveredColor(.rgb) { return }
      if (k == "h" || e.keyCode == 4), copyHoveredColor(.hex) { return }
    }
    if crop.isEmpty && !fixed && !completeOnRelease && !hasControlMods,
      let t = Tool.matchingShortcut(k, keyCode: e.keyCode)
    {
      choose(t)
      return
    }
    guard !crop.isEmpty, !isEditing else { return }
    if e.keyCode == 51 || e.keyCode == 117 {
      removeSelected()
      return
    }
    if e.modifierFlags.contains(.command) {
      switch k {
      case "z": history(e.modifierFlags.contains(.shift))
      case "0": zoomTo(1)
      case "1": zoomTo(0)
      case "+", "=": zoomTo(1.25)
      case "-": zoomTo(0.8)
      case "s": output?(.save)
      case "c": output?(.copy)
      case "p": output?(.pin)
      case "e": toggleOCR()
      case "b":
        if isWindowedStudio { onToggleSidebar?() } else { super.keyDown(with: e) }
      default: super.keyDown(with: e)
      }
    } else if e.keyCode == 36 || e.keyCode == 76 {
      output?(.copy)
    } else if e.keyCode == 49 {
      space = true
    } else if !hasControlMods && k == "e" {
      toggleOCR()
    } else if !hasControlMods && k == "b" {
      if isWindowedStudio {
        onToggleSidebar?()
      } else if !fixed {
        output?(.studioBackground)
      }
    } else if !hasControlMods, let t = Tool.matchingShortcut(k, keyCode: e.keyCode) {
      choose(t)
    } else if !locked || selection != nil, (123...126).contains(e.keyCode) {
      let d = CGFloat(e.modifierFlags.contains(.shift) ? 10 : 1) / scale
      if let m = selection {
        replaceSelected(
          m.moved(
            dx: e.keyCode == 123 ? -d : e.keyCode == 124 ? d : 0,
            dy: e.keyCode == 125 ? d : e.keyCode == 126 ? -d : 0, within: crop))
        return
      }
      crop = moved(
        crop, dx: e.keyCode == 123 ? -d : e.keyCode == 124 ? d : 0,
        dy: e.keyCode == 125 ? d : e.keyCode == 126 ? -d : 0)
      if selectedWindow == nil { windowShot = nil }
      edits.resetCrop()
      prepared = nil
      refresh()
    } else {
      super.keyDown(with: e)
    }
  }
}

extension CanvasView: NSTextFieldDelegate {
  func controlTextDidEndEditing(_ obj: Notification) { finishText() }
  func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
    if selector == #selector(NSResponder.cancelOperation(_:)) {
      finishText(cancel: true)
      return true
    }
    if selector == #selector(NSResponder.insertNewline(_:)) {
      finishText()
      return true
    }
    return false
  }
}
