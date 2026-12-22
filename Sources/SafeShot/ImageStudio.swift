import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers

@MainActor final class ImageStudioState: ObservableObject {
  @Published var sidebarOpen: Bool
  @Published var zoomPercent: Int = 100
  @Published var outputPixelSize: CGSize
  @Published var systemWallpapers: [SystemWallpaperEntry] = []
  @Published var wallpaperThumbs: [String: CGImage] = [:]
  @Published var silkThumbs: [Int: CGImage] = [:]
  @Published var copiedFlash = false

  init(sidebarOpen: Bool, initialPixelSize: CGSize) {
    self.sidebarOpen = sidebarOpen
    self.outputPixelSize = initialPixelSize
  }

  func loadWallpapersIfNeeded() {
    guard systemWallpapers.isEmpty || silkThumbs.isEmpty else { return }
    Task { @MainActor [weak self] in
      let (discovered, thumbs, silks) = await Task.detached(priority: .utility) {
        var silkMap = [Int: CGImage]()
        for preset in AppleSilkPreset.all {
          if let img = ImageBackgroundRenderer.silkThumbnail(for: preset.id) {
            silkMap[preset.id] = img
          }
        }
        let items = SystemWallpaperCatalog.discover()
        var map = [String: CGImage]()
        for entry in items {
          if let cg = SystemWallpaperCatalog.thumbnail(for: entry.url, maxPixelSize: 140) {
            map[entry.id] = cg
          }
        }
        return (items, map, silkMap)
      }.value
      guard let self else { return }
      self.silkThumbs = silks
      self.systemWallpapers = discovered
      self.wallpaperThumbs = thumbs
    }
  }
}

/// Renders the live Apple-wallpaper / gradient / blurred / solid background,
/// elevation shadow, inset card, and rounded corners around the `CanvasView`
/// inside the Windowed Image Studio without shifting `CanvasView`'s coordinate system.
final class ImageStudioBackdropView: NSView {
  private weak var canvas: CanvasView?
  private weak var clipView: NSClipView?
  private var imageRect = CGRect.zero
  private var cachedFill: ImageBackdropFill?
  private var cachedAspectBucket: Int?
  private var cachedBackdrop: CGImage?
  private var pendingRenderKey: String?
  private var renderTask: Task<Void, Never>?
  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  func bind(canvas: CanvasView, clip: NSClipView) {
    self.canvas = canvas
    self.clipView = clip
    clip.postsBoundsChangedNotifications = true
    NotificationCenter.default.addObserver(
      self, selector: #selector(boundsChanged), name: NSView.boundsDidChangeNotification,
      object: clip)
    refresh()
  }

  @objc private func boundsChanged(_ note: Notification) {
    refresh()
  }

  func invalidateCache() {
    cachedFill = nil
    cachedAspectBucket = nil
    cachedBackdrop = nil
    pendingRenderKey = nil
    renderTask?.cancel()
    refresh()
  }

  func refresh() {
    guard let clip = clipView, let doc = clip.documentView else { return }
    let visible = convert(doc.bounds, from: doc)
    imageRect = visible
    updateCanvasCornerClip()
    needsDisplay = true
  }

  private func updateCanvasCornerClip() {
    guard let canvas else { return }
    let style = canvas.controls.background
    canvas.wantsLayer = true
    if style.isActive && style.inset <= 0.5 && !style.autoBalance {
      canvas.layer?.cornerRadius = CGFloat(style.cornerRadius)
      canvas.layer?.masksToBounds = style.cornerRadius > 0.5
    } else {
      canvas.layer?.cornerRadius = 0
      canvas.layer?.masksToBounds = false
    }
  }

  override func draw(_ dirtyRect: NSRect) {
    guard !imageRect.isEmpty, let canvas, let c = NSGraphicsContext.current?.cgContext else { return }
    let style = canvas.controls.background

    if !style.isActive {
      // Clean neutral shadow & subtle border around the raw screenshot
      c.saveGState()
      c.setFillColor(NSColor.black.cgColor)
      c.setShadow(
        offset: CGSize(width: 0, height: -5), blur: 18,
        color: CGColor(gray: 0, alpha: 0.24))
      c.fill(imageRect)
      c.restoreGState()

      c.saveGState()
      c.setStrokeColor(NSColor.labelColor.withAlphaComponent(0.12).cgColor)
      c.setLineWidth(1)
      c.stroke(imageRect.insetBy(dx: -0.5, dy: -0.5))
      c.restoreGState()
      return
    }

    let mag = imageRect.width / max(1, canvas.bounds.width)
    let m = ImageBackgroundRenderer.metrics(
      for: CGSize(width: canvas.source.width, height: canvas.source.height),
      scale: canvas.scale, style: style, sourceImage: canvas.source)
    let ptScale = mag / max(1, canvas.scale)

    let backdropW = m.canvasSize.width * ptScale
    let backdropH = m.canvasSize.height * ptScale
    let cardW = m.cardRect.width * ptScale
    let cardH = m.cardRect.height * ptScale
    let imgOffsetX = (m.imageRect.minX - m.cardRect.minX) * ptScale
    let imgOffsetY = (m.imageRect.minY - m.cardRect.minY) * ptScale

    let cardRect = CGRect(
      x: imageRect.minX - imgOffsetX,
      y: imageRect.minY - imgOffsetY,
      width: cardW,
      height: cardH)
    let backdropRect = CGRect(
      x: cardRect.midX - backdropW / 2,
      y: cardRect.midY - backdropH / 2,
      width: backdropW,
      height: backdropH)

    // Render/reuse preview backdrop bitmap keyed only by (fill, quantized aspect bucket)
    // asynchronously off the main thread so slider drags & pinch-zoom stay locked at 120fps.
    // Solid fills draw directly in <0.01ms with zero bitmap allocation or async task.
    var isSolidFill = false
    if case .solid = style.fill {
      isSolidFill = true
      pendingRenderKey = nil
      renderTask?.cancel()
    } else {
      let aspect = backdropW / max(1, backdropH)
      let aspectBucket = Int((aspect * 10).rounded())
      if cachedFill != style.fill || cachedAspectBucket != aspectBucket || cachedBackdrop == nil {
        let maxPreviewDim: CGFloat = 960
        let scaleFit = min(1, maxPreviewDim / max(1, max(backdropW, backdropH)))
        let renderW = max(32, Int((backdropW * scaleFit).rounded()))
        let renderH = max(32, Int((backdropH * scaleFit).rounded()))
        let reqKey = "\(style.fill)-\(aspectBucket)"
        if pendingRenderKey != reqKey {
          pendingRenderKey = reqKey
          renderTask?.cancel()
          let reqFill = style.fill
          let reqSource = canvas.source
          renderTask = Task { @MainActor [weak self] in
            let rendered = await Task.detached(priority: .userInitiated) {
              ImageBackgroundRenderer.renderBackdropImage(
                fill: reqFill, size: CGSize(width: renderW, height: renderH),
                referenceImage: reqSource)
            }.value
            guard let self, !Task.isCancelled, self.pendingRenderKey == reqKey else { return }
            self.cachedFill = reqFill
            self.cachedAspectBucket = aspectBucket
            self.cachedBackdrop = rendered
            self.pendingRenderKey = nil
            self.needsDisplay = true
          }
        }
      }
    }

    // Outer frame shadow around the wallpaper canvas itself
    c.saveGState()
    let outerPath = CGPath(roundedRect: backdropRect, cornerWidth: 10, cornerHeight: 10, transform: nil)
    c.setFillColor(NSColor.black.cgColor)
    c.setShadow(
      offset: CGSize(width: 0, height: -6), blur: 20,
      color: CGColor(gray: 0, alpha: 0.28))
    c.addPath(outerPath)
    c.fillPath()
    c.restoreGState()

    c.saveGState()
    c.addPath(outerPath)
    c.clip()
    if case .solid(let color) = style.fill {
      c.setFillColor(NSColor(srgbRed: color.r, green: color.g, blue: color.b, alpha: 1).cgColor)
      c.fill(backdropRect)
    } else if !isSolidFill, let cachedBackdrop {
      c.interpolationQuality = .high
      c.draw(cachedBackdrop, in: backdropRect)
    } else {
      c.setFillColor(NSColor(srgbRed: 0.14, green: 0.16, blue: 0.22, alpha: 1).cgColor)
      c.fill(backdropRect)
    }

    let cornerPt = m.cornerRadiusPx * ptScale
    let cardPath = CGPath(
      roundedRect: cardRect, cornerWidth: cornerPt, cornerHeight: cornerPt, transform: nil)

    // Two-layer macOS elevation shadow beneath the screenshot card
    if style.shadow > 0.01 {
      let sh = CGFloat(min(1, max(0, style.shadow)))
      c.saveGState()
      c.setFillColor(CGColor(gray: 0, alpha: 1))
      c.setShadow(
        offset: CGSize(width: 0, height: -10 * mag * sh),
        blur: 32 * mag * sh,
        color: CGColor(gray: 0, alpha: 0.38 * sh))
      c.addPath(cardPath)
      c.fillPath()
      c.setShadow(
        offset: CGSize(width: 0, height: -2 * mag * sh),
        blur: 8 * mag * sh,
        color: CGColor(gray: 0, alpha: 0.22 * sh))
      c.addPath(cardPath)
      c.fillPath()
      c.restoreGState()
    }

    // Inset / auto-balance card backing
    c.saveGState()
    c.addPath(cardPath)
    c.setFillColor(
      NSColor(
        srgbRed: CGFloat(m.edgeColor.r), green: CGFloat(m.edgeColor.g),
        blue: CGFloat(m.edgeColor.b), alpha: 1
      ).cgColor)
    c.fillPath()
    c.addPath(cardPath)
    c.setStrokeColor(CGColor(gray: 1, alpha: 0.22))
    c.setLineWidth(max(0.75, 0.75 * mag))
    c.strokePath()
    c.restoreGState()
    c.restoreGState()
  }
}

/// Main `contentView` for the Windowed Image Studio.
/// Keeps `scroller: NSScrollView` (with `documentView == canvas`) as a direct subview
/// so all editor tests and `--ui-review` expectations continue to hold.
@MainActor final class ImageStudioWorkspaceView: NSView {
  let canvas: CanvasView
  let state: ImageStudioState
  let scroller: NSScrollView
  private let stageMatHost: NSHostingView<StudioMat>
  private let backdropView: ImageStudioBackdropView
  private let topHost: NSHostingView<ImageStudioTopBar>
  private let sidebarHost: NSHostingView<ImageStudioSidebar>
  private let bottomHost: NSHostingView<ImageStudioBottomBar>
  private var cancellables = Set<AnyCancellable>()
  private var userManuallyZoomed = false
  private var lastAutoZoom: CGFloat?
  private var lastBackground: ImageBackgroundStyle

  private let sidebarWidth: CGFloat = 264
  private let bottomHeight: CGFloat = 42
  private var topHeight: CGFloat {
    canvas.controls.showsAttributes ? 94 : 54
  }

  init(frame: CGRect, canvas: CanvasView, state: ImageStudioState) {
    self.canvas = canvas
    self.state = state
    self.lastBackground = canvas.controls.background
    self.scroller = NSScrollView(frame: .zero)
    self.stageMatHost = NSHostingView(rootView: StudioMat())
    self.backdropView = ImageStudioBackdropView(frame: .zero)
    self.topHost = NSHostingView(
      rootView: ImageStudioTopBar(
        controls: canvas.controls, state: state,
        onToggleSidebar: {}, onUndo: {}, onRedo: {}, onFocusCanvas: {}))
    self.sidebarHost = NSHostingView(
      rootView: ImageStudioSidebar(controls: canvas.controls, state: state, onFocusCanvas: {}))
    self.bottomHost = NSHostingView(
      rootView: ImageStudioBottomBar(
        controls: canvas.controls, state: state,
        onZoom: { _ in }, onFit: {}, makeProvider: { NSItemProvider() }))
    super.init(frame: frame)

    topHost.sizingOptions = []
    sidebarHost.sizingOptions = []
    bottomHost.sizingOptions = []
    stageMatHost.sizingOptions = []

    // Wire interactive closures
    topHost.rootView = ImageStudioTopBar(
      controls: canvas.controls,
      state: state,
      onToggleSidebar: { [weak self] in
        guard let self else { return }
        self.state.sidebarOpen.toggle()
        self.needsLayout = true
        self.layoutSubtreeIfNeeded()
        if !self.userManuallyZoomed { self.fitToStage() }
        self.window?.makeFirstResponder(self.canvas)
      },
      onUndo: { [weak self] in
        guard let self else { return }
        self.canvas.history(false)
        self.window?.makeFirstResponder(self.canvas)
      },
      onRedo: { [weak self] in
        guard let self else { return }
        self.canvas.history(true)
        self.window?.makeFirstResponder(self.canvas)
      },
      onFocusCanvas: { [weak self] in
        guard let self else { return }
        self.window?.makeFirstResponder(self.canvas)
      })

    sidebarHost.rootView = ImageStudioSidebar(
      controls: canvas.controls,
      state: state,
      onFocusCanvas: { [weak self] in
        guard let self else { return }
        self.window?.makeFirstResponder(self.canvas)
      })

    bottomHost.rootView = ImageStudioBottomBar(
      controls: canvas.controls,
      state: state,
      onZoom: { [weak self] factor in
        guard let self else { return }
        self.userManuallyZoomed = true
        self.setZoom(factor)
      },
      onFit: { [weak self] in
        guard let self else { return }
        self.userManuallyZoomed = false
        self.fitToStage()
      },
      makeProvider: { [weak self] in
        guard let self else { return NSItemProvider() }
        let src = self.canvas.source
        let crop = self.canvas.crop
        let scale = self.canvas.scale
        let marks = self.canvas.marks
        let watermark = self.canvas.controls.watermark
        let background = self.canvas.controls.background
        let provider = NSItemProvider()
        provider.suggestedName = ExportSettings.filename()
        provider.registerDataRepresentation(forTypeIdentifier: UTType.png.identifier, visibility: .all) { completion in
          DispatchQueue.global(qos: .userInitiated).async {
            do {
              let safe = try SafeImage(
                source: src, crop: crop, scale: scale, marks: marks,
                watermark: watermark, background: background)
              completion(safe.png, nil)
            } catch {
              completion(nil, error)
            }
          }
          return nil
        }
        return provider
      })

    // Configure NSScrollView (direct subview!)
    scroller.contentView = CenterClipView(frame: .zero)
    scroller.borderType = .noBorder
    scroller.focusRingType = .none
    scroller.contentView.focusRingType = .none
    canvas.focusRingType = .none
    scroller.automaticallyAdjustsContentInsets = false
    scroller.scrollerStyle = .overlay
    scroller.autohidesScrollers = true
    scroller.hasVerticalScroller = true
    scroller.hasHorizontalScroller = true
    scroller.allowsMagnification = true
    scroller.minMagnification = 0.05
    scroller.maxMagnification = 16
    scroller.drawsBackground = false
    scroller.contentView.drawsBackground = false
    scroller.documentView = canvas

    // Subview z-order: mat -> live backdrop -> scroller (direct subview!) -> chrome bars
    addSubview(stageMatHost)
    addSubview(backdropView)
    addSubview(scroller)
    addSubview(sidebarHost)
    addSubview(topHost)
    addSubview(bottomHost)

    backdropView.bind(canvas: canvas, clip: scroller.contentView)

    canvas.isWindowedStudio = true
    canvas.onZoomRequest = { [weak self] target in
      guard let self else { return }
      if let target {
        self.setZoom(target)
      } else {
        self.userManuallyZoomed = false
        self.fitToStage()
      }
    }
    canvas.onToggleSidebar = { [weak self] in
      guard let self else { return }
      self.state.sidebarOpen.toggle()
      self.needsLayout = true
      self.layoutSubtreeIfNeeded()
      if !self.userManuallyZoomed { self.fitToStage() }
      self.window?.makeFirstResponder(self.canvas)
    }

    canvas.controls.backgroundChanged = { [weak self] in
      guard let self else { return }
      let next = self.canvas.controls.background
      let prev = self.lastBackground
      self.lastBackground = next
      let geometryChanged =
        prev.isActive != next.isActive
        || prev.padding != next.padding
        || prev.inset != next.inset
        || prev.autoBalance != next.autoBalance
        || prev.aspect != next.aspect
      if geometryChanged {
        self.updateOutputSize()
        if !self.userManuallyZoomed { self.fitToStage() }
      }
      self.backdropView.refresh()
    }

    canvas.controls.$tool.combineLatest(canvas.controls.$selection)
      .receive(on: RunLoop.main)
      .sink { [weak self] _, _ in
        guard let self else { return }
        self.needsLayout = true
      }
      .store(in: &cancellables)

    NotificationCenter.default.addObserver(
      self, selector: #selector(magnificationChanged),
      name: NSScrollView.didEndLiveMagnifyNotification, object: scroller)

    state.loadWallpapersIfNeeded()
    updateOutputSize()
  }

  required init?(coder: NSCoder) { fatalError() }

  @objc private func magnificationChanged() {
    userManuallyZoomed = true
    state.zoomPercent = max(1, Int((scroller.magnification * 100).rounded()))
    backdropView.refresh()
  }

  private func updateOutputSize() {
    let m = ImageBackgroundRenderer.metrics(
      for: CGSize(width: canvas.source.width, height: canvas.source.height),
      scale: canvas.scale, style: canvas.controls.background, sourceImage: canvas.source)
    if state.outputPixelSize != m.canvasSize {
      state.outputPixelSize = m.canvasSize
    }
  }

  private var stageFrame: CGRect {
    let sideW = state.sidebarOpen ? sidebarWidth : 0
    let topH = topHeight
    return CGRect(
      x: sideW,
      y: bottomHeight,
      width: max(120, bounds.width - sideW),
      height: max(120, bounds.height - topH - bottomHeight))
  }

  override func layout() {
    super.layout()
    let topH = topHeight
    let stage = stageFrame
    topHost.frame = CGRect(x: 0, y: bounds.height - topH, width: bounds.width, height: topH)
    bottomHost.frame = CGRect(x: 0, y: 0, width: bounds.width, height: bottomHeight)
    sidebarHost.isHidden = !state.sidebarOpen
    sidebarHost.frame = CGRect(
      x: 0, y: bottomHeight, width: state.sidebarOpen ? sidebarWidth : 0,
      height: max(0, bounds.height - topH - bottomHeight))
    stageMatHost.frame = stage
    backdropView.frame = stage
    scroller.frame = stage
    if let lastAuto = lastAutoZoom, abs(scroller.magnification - lastAuto) > 0.001 {
      userManuallyZoomed = true
      state.zoomPercent = max(1, Int((scroller.magnification * 100).rounded()))
    }
    if !userManuallyZoomed {
      fitToStage()
    } else {
      backdropView.refresh()
    }
  }

  func fitToStage() {
    let stage = stageFrame
    let style = canvas.controls.background
    let m = ImageBackgroundRenderer.metrics(
      for: CGSize(width: canvas.source.width, height: canvas.source.height),
      scale: canvas.scale, style: style, sourceImage: canvas.source)
    let totalPtW = m.canvasSize.width / max(1, canvas.scale)
    let totalPtH = m.canvasSize.height / max(1, canvas.scale)
    let margin: CGFloat = 28
    let availW = max(60, stage.width - margin * 2)
    let availH = max(60, stage.height - margin * 2)
    let fitW = availW / max(1, totalPtW)
    let fitH = availH / max(1, totalPtH)
    // Long captures stay readable and scroll vertically
    let targetZoom: CGFloat =
      totalPtH > 3 * totalPtW ? min(1, fitW) : min(1, min(fitW, fitH))
    scroller.minMagnification = min(0.05, targetZoom)
    scroller.magnification = max(scroller.minMagnification, targetZoom)
    lastAutoZoom = scroller.magnification
    let clip = scroller.contentView
    clip.scroll(to: clip.constrainBoundsRect(CGRect(origin: .zero, size: clip.bounds.size)).origin)
    scroller.reflectScrolledClipView(clip)
    state.zoomPercent = max(1, Int((scroller.magnification * 100).rounded()))
    backdropView.refresh()
  }

  func setZoom(_ target: CGFloat) {
    userManuallyZoomed = true
    scroller.magnification = max(scroller.minMagnification, min(scroller.maxMagnification, target))
    let clip = scroller.contentView
    clip.scroll(to: clip.constrainBoundsRect(CGRect(origin: .zero, size: clip.bounds.size)).origin)
    scroller.reflectScrolledClipView(clip)
    state.zoomPercent = max(1, Int((scroller.magnification * 100).rounded()))
    backdropView.refresh()
    window?.makeFirstResponder(canvas)
  }
}

enum ImageStudioLayout {
  @MainActor static func makeWindow(
    for canvas: CanvasView, on display: NSScreen, initialSidebarOpen: Bool = false,
    floating: Bool = false
  ) -> ShotPanel {
    let visible = display.visibleFrame
    let minSize = CGSize(width: 860, height: 580)
    let sidebarExtra: CGFloat = initialSidebarOpen ? 264 : 0
    let desiredW = max(minSize.width, min(visible.width - 64, max(980, canvas.bounds.width + 140 + sidebarExtra)))
    let desiredH = max(minSize.height, min(visible.height - 64, max(660, canvas.bounds.height + 180)))
    let frame = CGRect(
      x: floor(visible.midX - desiredW / 2),
      y: floor(visible.midY - desiredH / 2),
      width: floor(desiredW),
      height: floor(desiredH))

    let window = ShotPanel(windowedFrame: frame, minSize: minSize, floating: floating)
    window.title = tr("Shot42 图片编辑器", "Shot42 Image Editor")

    let state = ImageStudioState(
      sidebarOpen: initialSidebarOpen || canvas.controls.background.isActive,
      initialPixelSize: CGSize(width: canvas.source.width, height: canvas.source.height))
    let workspace = ImageStudioWorkspaceView(
      frame: CGRect(origin: .zero, size: frame.size), canvas: canvas, state: state)
    window.contentView = workspace
    window.initialFirstResponder = canvas
    workspace.layoutSubtreeIfNeeded()
    workspace.fitToStage()
    window.makeFirstResponder(canvas)
    return window
  }
}

// MARK: - Top Studio Chrome Bar

private struct ImageStudioTopBar: View {
  @ObservedObject var controls: Controls
  @ObservedObject var state: ImageStudioState
  let onToggleSidebar: () -> Void
  let onUndo: () -> Void
  let onRedo: () -> Void
  let onFocusCanvas: () -> Void

  @State private var stampPanel = false
  @AppStorage("mode") private var mode = 0
  @AppStorage("light") private var light = false
  @AppStorage("pad") private var pad = 4
  @AppStorage("step") private var step = 12
  @AppStorage("palette") private var palette = Palette.surround.rawValue

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 8) {
        // Left zone: Background toggle, OCR, Watermark (cleared for macOS traffic lights)
        HStack(spacing: 4) {
          Button(action: onToggleSidebar) {
            HStack(spacing: 4) {
              Image(systemName: "photo.artframe")
              Text(tr("背景", "Background")).font(.system(size: 12, weight: .medium))
            }
            .foregroundStyle(state.sidebarOpen || controls.background.isActive ? Color.white : Color.primary)
            .padding(.horizontal, 9).frame(height: 28)
            .background(
              state.sidebarOpen || controls.background.isActive
                ? iris : Color.primary.opacity(0.07),
              in: RoundedRectangle(cornerRadius: 7, style: .continuous))
          }
          .buttonStyle(PressFeedback())
          .help(tr("切换背景美化侧边栏", "Toggle Background Tool sidebar"))

          KeyButton(
            icon: "text.viewfinder", title: tr("识别文字  E", "Extract Text  E"),
            selected: controls.ocrPresented
          ) {
            controls.toggleOCR?()
          }
          .popover(isPresented: $controls.ocrPresented, arrowEdge: .bottom) {
            OCRPopoverView(c: controls)
          }

          KeyButton(
            icon: "seal", title: tr("水印", "Watermark"), selected: controls.watermark.enabled
          ) {
            stampPanel.toggle()
          }
          .popover(isPresented: $stampPanel, arrowEdge: .bottom) {
            ScrollView {
              VStack(alignment: .leading, spacing: 12) {
                WatermarkForm(value: $controls.watermark)
                Button(tr("完成", "Done")) { stampPanel = false }
                  .disabled(controls.watermark.enabled && !controls.watermark.valid)
              }.padding().frame(width: 320)
            }.frame(width: 330, height: 410)
          }
        }

        Spacer(minLength: 6)

        // Center zone: Annotation tools + Undo/Redo
        HStack(spacing: 2) {
          ForEach(Tool.allCases, id: \.self) { t in
            KeyButton(
              icon: { Image(systemName: t.symbol) },
              title: t.title + "  " + t.numberKey + " / " + t.key.uppercased(),
              selected: controls.active == t
            ) {
              controls.select?(t)
              onFocusCanvas()
            }
          }
          Divider().frame(height: 18).padding(.horizontal, 4)
          KeyButton(icon: "arrow.uturn.backward", title: tr("撤销  ⌘Z", "Undo  ⌘Z")) {
            onUndo()
          }.disabled(!controls.undo)
          KeyButton(icon: "arrow.uturn.forward", title: tr("重做  ⇧⌘Z", "Redo  ⇧⌘Z")) {
            onRedo()
          }.disabled(!controls.redo)
        }
        .padding(.horizontal, 6).padding(.vertical, 3)
        .background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

        Spacer(minLength: 6)

        // Right zone: Save & Primary Done/Copy
        HStack(spacing: 6) {
          Button {
            controls.action?(.save)
          } label: {
            Text(tr("保存…", "Save…")).font(.system(size: 12.5, weight: .medium))
              .padding(.horizontal, 4)
          }
          .controlSize(.regular)
          .help(tr("保存 PNG  ⌘S", "Save PNG  ⌘S"))

          Button {
            controls.action?(.copy)
          } label: {
            Label(
              controls.editingPin ? tr("更新贴图", "Update Pin") : tr("完成并复制", "Done"),
              systemImage: "checkmark"
            )
            .font(.system(size: 12.5, weight: .semibold))
            .padding(.horizontal, 4)
          }
          .controlSize(.regular)
          .mainAction()
          .help(tr("完成并复制到剪贴板  ↩", "Finish and copy to clipboard  ↩"))
        }
      }
      .padding(.leading, 78).padding(.trailing, 14)
      .frame(height: 54)

      if controls.showsAttributes {
        Divider()
        contextualStyleRow
          .frame(height: 39)
      }
      Divider()
    }
    .panelSurface()
    .onChange(of: palette) { _, _ in controls.updateMask?() }
    .onChange(of: mode) { _, _ in controls.updateMask?() }
    .onChange(of: pad) { _, _ in controls.updateMask?() }
    .onChange(of: light) { _, _ in controls.updateMask?() }
    .onChange(of: step) { _, _ in controls.updateMask?() }
  }

  private var contextualStyleRow: some View {
    HStack(spacing: 8) {
      HStack(spacing: 5) {
        Text(controls.active.numberKey)
          .font(.system(size: 11, weight: .semibold, design: .rounded).monospacedDigit())
          .foregroundStyle(irisInk)
          .frame(minWidth: 18, minHeight: 18)
          .background(irisInk.opacity(0.14), in: RoundedRectangle(cornerRadius: 5))
        Text(controls.active.title).font(.caption.weight(.medium)).foregroundStyle(.secondary)
      }
      Divider().frame(height: 16)

      if controls.active == .mask {
        ForEach(Mode.allCases, id: \.rawValue) { m in
          Button {
            mode = m.rawValue
            onFocusCanvas()
          } label: {
            Text(m.label)
              .font(.caption.weight(mode == m.rawValue ? .semibold : .regular))
              .padding(.horizontal, 8).frame(height: 24)
              .background(
                mode == m.rawValue ? irisInk.opacity(0.16) : .primary.opacity(0.05),
                in: RoundedRectangle(cornerRadius: 6))
          }.buttonStyle(.plain)
        }
        Divider().frame(height: 16)
        Menu {
          Picker(tr("配色", "Palette"), selection: $palette) {
            ForEach(Palette.allCases, id: \.rawValue) { Text($0.name).tag($0.rawValue) }
          }
          Toggle(tr("浅色纹理", "Light textures"), isOn: $light)
          Picker(tr("保护边距", "Safety margin"), selection: $pad) {
            ForEach(Array(Set([0, 2, 4, 8, 12, pad])).sorted(), id: \.self) {
              Text("\($0) pt").tag($0)
            }
          }
          Picker(tr("纹理尺寸", "Texture size"), selection: $step) {
            ForEach(Array(Set([4, 8, 12, 16, 24, 32, step])).sorted(), id: \.self) {
              Text("\($0) px").tag($0)
            }
          }
        } label: {
          Label(tr("打码选项", "Mask Options"), systemImage: "slider.horizontal.3").font(.caption)
        }.menuStyle(.borderlessButton).fixedSize()
      } else if controls.active == .highlight {
        KeyButton(
          icon: "rectangle.inset.filled", title: tr("矩形高亮", "Rectangle spotlight"),
          selected: !controls.highlightOval
        ) { controls.toggleHighlightOval?(false); onFocusCanvas() }
        KeyButton(
          icon: "oval.inset.filled", title: tr("椭圆高亮", "Ellipse spotlight"),
          selected: controls.highlightOval
        ) { controls.toggleHighlightOval?(true); onFocusCanvas() }
        Divider().frame(height: 16)
        Text(tr("背景压暗", "Dim")).font(.caption).foregroundStyle(.secondary)
        Slider(
          value: Binding(
            get: { controls.highlightOpacity },
            set: { controls.changeHighlightOpacity?($0) }),
          in: 0.15...0.85,
          onEditingChanged: { editing in
            if !editing { controls.commitHighlightOpacity?(controls.highlightOpacity) }
          }
        ).controlSize(.small).frame(width: 110)
        Text("\(Int((controls.highlightOpacity * 100).rounded()))%")
          .font(.caption.monospacedDigit()).foregroundStyle(.secondary).frame(width: 34)
      } else {
        ForEach(controls.inks.indices, id: \.self) { i in
          Button {
            controls.color = i
            controls.change?()
            onFocusCanvas()
          } label: {
            Circle().fill(Color(nsColor: controls.inks[i])).frame(width: 16, height: 16)
              .overlay(Circle().stroke(Color.gray.opacity(0.45)))
              .padding(2.5)
              .overlay(Circle().stroke(controls.color == i ? Color.primary : .clear, lineWidth: 1.5))
          }.buttonStyle(.plain)
        }
        Divider().frame(height: 16)
        if controls.active == .text || controls.active == .number {
          Menu {
            ForEach(
              Array(Set([12, 14, 16, 18, 20, 24, 28, 32, 40, 48, 64, 80, controls.size])).sorted(),
              id: \.self
            ) { value in
              Button("\(value) pt") {
                controls.size = value
                controls.change?()
                onFocusCanvas()
              }
            }
          } label: {
            Text("\(controls.size) pt").font(.caption.monospacedDigit())
          }.fixedSize()
        } else {
          ForEach([2, 3, 5, 8], id: \.self) { w in
            Button {
              controls.weight = w
              controls.change?()
              onFocusCanvas()
            } label: {
              Circle().frame(width: CGFloat(w) + 2, height: CGFloat(w) + 2)
                .frame(width: 22, height: 22)
                .background(controls.weight == w ? iris.opacity(0.22) : .clear, in: Circle())
            }.buttonStyle(.plain).help(tr("粗细 \(w)", "Width \(w)"))
          }
          if controls.active == .arrow || controls.active == .line {
            Divider().frame(height: 16)
            KeyButton(
              icon: "line.diagonal", title: tr("直线", "Straight"), selected: !controls.curved
            ) { controls.toggleCurve?(false); onFocusCanvas() }
            KeyButton(
              icon: "point.topleft.down.to.point.bottomright.curvepath",
              title: tr("曲线", "Curved"), selected: controls.curved
            ) { controls.toggleCurve?(true); onFocusCanvas() }
          }
        }
      }

      if controls.selection != nil {
        Divider().frame(height: 16)
        KeyButton(icon: "trash", title: tr("删除选中标注  ⌫", "Delete annotation  ⌫")) {
          controls.remove?()
          onFocusCanvas()
        }
      }
    }
    .padding(.horizontal, 14)
  }
}

// MARK: - Left Background Inspector Sidebar (CleanShot Background Tool)

private struct ImageStudioSidebar: View {
  @ObservedObject var controls: Controls
  @ObservedObject var state: ImageStudioState
  let onFocusCanvas: () -> Void
  @State private var customColor = Color.indigo

  private func pickCustomWallpaper() {
    let panel = NSOpenPanel()
    panel.allowedContentTypes = [.png, .jpeg, .tiff, .heic]
    panel.allowsMultipleSelection = false
    if panel.runModal() == .OK, let url = panel.url {
      controls.background.fill = .customImage(url)
    }
    onFocusCanvas()
  }

  var body: some View {
    HStack(spacing: 0) {
      ScrollView(.vertical, showsIndicators: false) {
        VStack(alignment: .leading, spacing: 14) {
          // None button
          Button {
            controls.background.fill = .none
            onFocusCanvas()
          } label: {
            Text(tr("无背景", "None"))
              .font(.system(size: 12.5, weight: .semibold))
              .frame(maxWidth: .infinity).frame(height: 30)
              .background(.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
              .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                  .strokeBorder(!controls.background.isActive ? iris : .primary.opacity(0.10), lineWidth: !controls.background.isActive ? 2 : 1)
              )
          }
          .buttonStyle(.plain)

          // Wallpapers (Apple Silk + System Desktop Wallpapers + Custom Upload)
          VStack(alignment: .leading, spacing: 7) {
            Text(tr("苹果风壁纸", "Wallpapers")).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 4), spacing: 6) {
              ForEach(AppleSilkPreset.all) { preset in
                let selected = controls.background.fill == .appleSilk(preset.id)
                Button {
                  controls.background.fill = .appleSilk(preset.id)
                  onFocusCanvas()
                } label: {
                  Group {
                    if let thumb = state.silkThumbs[preset.id] {
                      Image(decorative: thumb, scale: 2).resizable().scaledToFill()
                    } else {
                      LinearGradient(
                        colors: [preset.baseTop.swiftUIColor, preset.wave1.swiftUIColor],
                        startPoint: .topLeading, endPoint: .bottomTrailing)
                    }
                  }
                  .frame(height: 38).clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                  .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                      .strokeBorder(selected ? iris : .primary.opacity(0.14), lineWidth: selected ? 2.5 : 1)
                  )
                }
                .buttonStyle(.plain)
                .help(preset.name)
              }

              ForEach(state.systemWallpapers) { entry in
                let selected = controls.background.fill == .systemWallpaper(entry.url)
                Button {
                  controls.background.fill = .systemWallpaper(entry.url)
                  onFocusCanvas()
                } label: {
                  Group {
                    if let cg = state.wallpaperThumbs[entry.id] {
                      Image(decorative: cg, scale: 2).resizable().scaledToFill()
                    } else {
                      Color.primary.opacity(0.08)
                    }
                  }
                  .frame(height: 38).clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                  .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                      .strokeBorder(selected ? iris : .primary.opacity(0.14), lineWidth: selected ? 2.5 : 1)
                  )
                }
                .buttonStyle(.plain)
                .help(entry.name)
              }

              // Custom '+' wallpaper upload tile
              Button(action: pickCustomWallpaper) {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                  .strokeBorder(.secondary.opacity(0.45), style: StrokeStyle(lineWidth: 1.2, dash: [4, 3]))
                  .frame(height: 38)
                  .overlay(Image(systemName: "plus").font(.system(size: 14, weight: .medium)).foregroundStyle(.secondary))
              }
              .buttonStyle(.plain)
              .help(tr("导入本地壁纸图片…", "Import custom wallpaper…"))
            }
          }

          // Gradients
          VStack(alignment: .leading, spacing: 7) {
            Text(tr("精选渐变", "Gradients")).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 4), spacing: 6) {
              ForEach(GradientPreset.all) { preset in
                let selected = controls.background.fill == .gradient(preset.id)
                Button {
                  controls.background.fill = .gradient(preset.id)
                  onFocusCanvas()
                } label: {
                  RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(
                      LinearGradient(
                        colors: [preset.topLeft.swiftUIColor, preset.bottomRight.swiftUIColor],
                        startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(height: 30)
                    .overlay(
                      RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(selected ? iris : .primary.opacity(0.14), lineWidth: selected ? 2.5 : 1)
                    )
                }
                .buttonStyle(.plain)
                .help(preset.name)
              }
            }
          }

          // Blurred glass backdrops
          VStack(alignment: .leading, spacing: 7) {
            Text(tr("毛玻璃虚化", "Blurred")).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 2), spacing: 6) {
              ForEach(BlurredBackdropKind.allCases) { kind in
                let selected = controls.background.fill == .blurred(kind)
                Button {
                  controls.background.fill = .blurred(kind)
                  onFocusCanvas()
                } label: {
                  Text(kind.title)
                    .font(.caption.weight(selected ? .semibold : .regular))
                    .frame(maxWidth: .infinity).frame(height: 26)
                    .background(selected ? irisInk.opacity(0.16) : .primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 7))
                    .overlay(
                      RoundedRectangle(cornerRadius: 7)
                        .strokeBorder(selected ? iris : .primary.opacity(0.10), lineWidth: selected ? 1.5 : 1)
                    )
                }
                .buttonStyle(.plain)
              }
            }
          }

          // Plain colors
          VStack(alignment: .leading, spacing: 7) {
            Text(tr("纯色背景", "Plain Color")).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 6), spacing: 6) {
              ForEach(Array(RGBAColor.solidPresets.enumerated()), id: \.offset) { _, color in
                let selected = controls.background.fill == .solid(color)
                Button {
                  controls.background.fill = .solid(color)
                  onFocusCanvas()
                } label: {
                  Circle().fill(color.swiftUIColor).frame(width: 24, height: 24)
                    .overlay(
                      Circle().strokeBorder(selected ? irisInk : .primary.opacity(0.18), lineWidth: selected ? 2.5 : 1)
                    )
                    .overlay(
                      Circle().inset(by: 2.5).strokeBorder(selected ? Color.white : .clear, lineWidth: 1.5)
                    )
                }
                .buttonStyle(.plain)
              }
            }
            ColorPicker(tr("自定义纯色", "Custom color"), selection: $customColor, supportsOpacity: false)
              .font(.caption)
              .onChange(of: customColor) { _, newColor in
                if let ns = NSColor(newColor).usingColorSpace(.sRGB) {
                  controls.background.fill = .solid(
                    RGBAColor(
                      r: Double(ns.redComponent), g: Double(ns.greenComponent),
                      b: Double(ns.blueComponent)))
                }
              }
          }

          Divider()

          // Padding
          VStack(alignment: .leading, spacing: 3) {
            HStack {
              Text(tr("外边距 Padding", "Padding")).font(.caption).foregroundStyle(.secondary)
              Spacer()
              Text("\(Int(controls.background.padding.rounded()))")
                .font(.caption2.monospacedDigit())
                .padding(.horizontal, 6).padding(.vertical, 1.5)
                .background(.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 4))
            }
            Slider(
              value: Binding(
                get: { controls.background.padding },
                set: { val in
                  var bg = controls.background
                  if !bg.isActive { bg.fill = .appleSilk(0) }
                  bg.padding = val
                  controls.background = bg
                }),
              in: 0...160
            ).controlSize(.small)
          }

          // Inset + Auto-balance
          HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
              Text(tr("内衬 Inset", "Inset")).font(.caption).foregroundStyle(.secondary)
              Slider(
                value: Binding(
                  get: { controls.background.inset },
                  set: { val in
                    var bg = controls.background
                    if !bg.isActive { bg.fill = .appleSilk(0) }
                    bg.inset = val
                    controls.background = bg
                  }),
                in: 0...48
              ).controlSize(.small)
            }
            Toggle(
              tr("自动均衡", "Auto-balance"),
              isOn: Binding(
                get: { controls.background.autoBalance },
                set: { val in
                  var bg = controls.background
                  if !bg.isActive { bg.fill = .appleSilk(0) }
                  bg.autoBalance = val
                  controls.background = bg
                })
            )
            .font(.caption)
            .toggleStyle(.checkbox)
            .fixedSize()
          }

          // Shadow + Corners side-by-side (CleanShot style)
          HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
              HStack {
                Text(tr("阴影", "Shadow")).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Text("\(Int((controls.background.shadow * 100).rounded()))%")
                  .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
              }
              Slider(
                value: Binding(
                  get: { controls.background.shadow },
                  set: { val in
                    var bg = controls.background
                    if !bg.isActive { bg.fill = .appleSilk(0) }
                    bg.shadow = val
                    controls.background = bg
                  }),
                in: 0...1
              ).controlSize(.small)
            }
            VStack(alignment: .leading, spacing: 3) {
              HStack {
                Text(tr("圆角", "Corners")).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Text("\(Int(controls.background.cornerRadius.rounded()))")
                  .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
              }
              Slider(
                value: Binding(
                  get: { controls.background.cornerRadius },
                  set: { val in
                    var bg = controls.background
                    if !bg.isActive { bg.fill = .appleSilk(0) }
                    bg.cornerRadius = val
                    controls.background = bg
                  }),
                in: 0...48
              ).controlSize(.small)
            }
          }

          // Aspect Ratio
          VStack(alignment: .leading, spacing: 6) {
            Text(tr("画幅比例", "Aspect Ratio")).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 5), count: 3), spacing: 5) {
              ForEach(FrameAspect.allCases) { aspect in
                let selected = controls.background.aspect == aspect
                Button {
                  var bg = controls.background
                  if !bg.isActive { bg.fill = .appleSilk(0) }
                  bg.aspect = aspect
                  controls.background = bg
                  onFocusCanvas()
                } label: {
                  Text(aspect == .auto ? tr("自适应", "Auto") : aspect.title)
                    .font(.caption2.weight(selected ? .semibold : .regular))
                    .lineLimit(1).minimumScaleFactor(0.8)
                    .frame(maxWidth: .infinity).frame(height: 24)
                    .background(selected ? irisInk.opacity(0.16) : .primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 6))
                    .overlay(
                      RoundedRectangle(cornerRadius: 6)
                        .strokeBorder(selected ? iris : .clear, lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)
              }
            }
          }
        }
        .padding(14)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      Divider()
    }
    .panelSurface()
  }
}

// MARK: - Bottom Status & Drag-Delivery Bar

private struct ImageStudioBottomBar: View {
  @ObservedObject var controls: Controls
  @ObservedObject var state: ImageStudioState
  let onZoom: (CGFloat) -> Void
  let onFit: () -> Void
  let makeProvider: () -> NSItemProvider

  var body: some View {
    VStack(spacing: 0) {
      Divider()
      ZStack {
        HStack(spacing: 10) {
          Menu {
            Button(tr("适应窗口  ⌘1", "Fit to Window  ⌘1"), action: onFit)
            Divider()
            Button("50%") { onZoom(0.5) }
            Button("100%") { onZoom(1.0) }
            Button("150%") { onZoom(1.5) }
            Button("200%") { onZoom(2.0) }
          } label: {
            Text("\(state.zoomPercent)%")
              .font(.caption.monospacedDigit().weight(.medium))
              .padding(.horizontal, 8).frame(height: 24)
              .background(.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 6))
          }
          .menuStyle(.borderlessButton).fixedSize()

          Text("\(Int(state.outputPixelSize.width)) × \(Int(state.outputPixelSize.height)) px")
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)

          Spacer()

          HStack(spacing: 4) {
            if controls.scroll {
              KeyButton(
                icon: "arrow.up.and.down.square",
                title: controls.hasMarks
                  ? tr("撤销全部标注后可截长图", "Undo annotations to scroll capture")
                  : tr("继续滚动截长图", "Continue scrolling capture")
              ) {
                controls.action?(.scroll)
              }.disabled(controls.hasMarks)
            }
            KeyButton(
              icon: controls.editingPin ? "pin.fill" : "pin",
              title: controls.editingPin ? tr("更新贴图  ⌘P", "Update pin  ⌘P") : tr("悬浮贴图  ⌘P", "Pin to screen  ⌘P")
            ) {
              controls.action?(.pin)
            }
            KeyButton(icon: "doc.on.doc", title: tr("复制并完成  ⌘C", "Copy and finish  ⌘C")) {
              controls.action?(.copy)
            }
          }
        }
        .padding(.horizontal, 14)

        // CleanShot-style "Drag Me" draggable PNG pill
        HStack(spacing: 6) {
          Image(systemName: "line.3.horizontal").font(.system(size: 10)).foregroundStyle(.secondary)
          Text(tr("拖拽分享 PNG", "Drag Me")).font(.caption.weight(.medium))
          Image(systemName: "line.3.horizontal").font(.system(size: 10)).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 14).frame(height: 26)
        .background(.primary.opacity(0.075), in: Capsule())
        .overlay(Capsule().strokeBorder(.primary.opacity(0.12), lineWidth: 0.75))
        .onDrag { makeProvider() }
        .help(tr("直接拖动此胶囊，将成品 PNG 分享到微信、飞书、Notion 或访达", "Drag this pill to share the finished PNG into any app or Finder"))
      }
      .frame(height: 41)
    }
    .panelSurface()
  }
}
