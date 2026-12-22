import SwiftUI
import UniformTypeIdentifiers

struct CaptureDelivery {
  let autoCopy: Bool
  let floating: Bool
  let preview: Bool
  let corner: Int

  init(_ defaults: UserDefaults = .standard) {
    autoCopy = defaults.object(forKey: "autoCopy") as? Bool ?? true
    // A capture always has an accessible destination, even with copying disabled.
    floating = !autoCopy || (defaults.object(forKey: "floatCapture") as? Bool ?? true)
    preview = defaults.object(forKey: "preview") as? Bool ?? true
    let value = defaults.object(forKey: "corner") as? Int ?? 2
    corner = (0...3).contains(value) ? value : 2
  }

  @MainActor func deliver(_ safe: SafeImage, to board: NSPasteboard) throws -> String {
    if autoCopy { try safe.copy(to: board) }
    return autoCopy ? tr("已复制", "Copied") : tr("已截图", "Captured")
  }
}

struct SafeImage {
  let image: CGImage
  let png: Data
  let stampLayers: PreviewLayers?
  init(
    source: CGImage, crop: CGRect, scale: CGFloat, marks: [Mark],
    watermark: Watermark = Watermark(),
    background: ImageBackgroundStyle = ImageBackgroundStyle()
  ) throws {
    let flat = try Raster.render(source, crop: crop, scale: scale, marks: marks)
    let framed = try ImageBackgroundRenderer.apply(background, to: flat, scale: scale)
    let image = try watermark.apply(framed)
    // Only keep the already-redacted pixels when a stamp or background needs to remain editable.
    stampLayers =
      (watermark.enabled || background.isActive)
      ? PreviewLayers(image: flat, scale: scale, marks: [], watermark: watermark, background: background)
      : nil
    self.image = image
    self.png = try Raster.png(image)
  }
  @MainActor func copy(to p: NSPasteboard = .general) throws {
    p.clearContents()
    guard p.setData(png, forType: .png) else { throw ShotError.paste }
  }
  private static var dragStagingDirectory: URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("Shot42Drag", isDirectory: true)
  }
  static func purgeAbandonedDragFiles() {
    try? FileManager.default.removeItem(at: dragStagingDirectory)
  }
  func provider() -> NSItemProvider {
    let item = NSItemProvider()
    let filename = ExportSettings.filename()
    item.suggestedName = (filename as NSString).deletingPathExtension
    item.registerFileRepresentation(
      forTypeIdentifier: UTType.png.identifier, fileOptions: [], visibility: .all
    ) { [png] done in
      do {
        let dir = Self.dragStagingDirectory.appendingPathComponent(
          UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let fileURL = dir.appendingPathComponent(filename)
        try png.write(to: fileURL, options: .atomic)
        done(fileURL, false, nil)
      } catch {
        done(nil, false, error)
      }
      return nil
    }
    item.registerDataRepresentation(forTypeIdentifier: UTType.png.identifier, visibility: .all) {
      [png] done in
      done(png, nil)
      return nil
    }
    return item
  }
  func write(to url: URL) throws { try png.write(to: url, options: .atomic) }

  @MainActor func save() throws -> Bool {
    let panel = NSSavePanel()
    panel.allowedContentTypes = [.png]
    panel.level = .popUpMenu
    panel.nameFieldStringValue = ExportSettings.filename()
    panel.directoryURL = ExportSettings.directory
    guard panel.runModal() == .OK, let url = panel.url else { return false }
    try write(to: url)
    return true
  }
}

struct PreviewThumbnail: View {
  let safe: SafeImage
  let open: () -> Void
  @Environment(\.accessibilityReduceMotion) private var reduce
  @Environment(\.accessibilityReduceTransparency) private var solid
  @State private var hovered = false

  private var image: some View {
    Image(decorative: safe.image, scale: 2).resizable().scaledToFit()
      .frame(width: 244, height: 126)
  }

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: 13)
    image
      .background(Color(nsColor: stageNS), in: shape)
      .clipShape(shape)
      .overlay(shape.strokeBorder(.primary.opacity(0.1)).allowsHitTesting(false))
      .contentShape(Rectangle())
      .onTapGesture(perform: open)
      .onDrag {
        safe.provider()
      } preview: {
        image
      }
      .onHover { hovered = $0 }
      .help(tr("点击预览并编辑，拖动分享 PNG", "Click to edit or drag to share the PNG"))
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(tr("预览并编辑截图", "Preview and edit screenshot"))
      .accessibilityAddTraits(.isButton)
      .accessibilityAction(.default, open)
  }
}

final class PinnedImage: NSView {
  private final class PinButton: NSButton {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  }
  static let defaultHaloInset: CGFloat = 18
  var haloInset: CGFloat = 0 {
    didSet {
      needsLayout = true
      needsDisplay = true
    }
  }
  var effectiveHaloInset: CGFloat {
    min(haloInset, max(0, floor((min(bounds.width, bounds.height) - 28) / 2)))
  }
  var imageRect: CGRect {
    bounds.insetBy(dx: effectiveHaloInset, dy: effectiveHaloInset)
  }
  var close: (() -> Void)?
  var edit: (() -> Void)?
  private(set) var image: NSImage?
  private(set) var pixels: CGImage?
  private(set) var layers: PreviewLayers?

  func update(_ safe: SafeImage, layers: PreviewLayers?, initialSize: CGSize? = nil) {
    // Keep the original point size as the zoom reference, even after several edits.
    let size = initialSize ?? image?.size ?? imageRect.size
    pixels = safe.image
    self.layers = layers ?? safe.stampLayers
    image = NSImage(cgImage: safe.image, size: size)
    needsDisplay = true
  }

  private lazy var unpin = button("pin.slash.fill", tr("取消贴图", "Unpin"), #selector(dismissPin))
  private lazy var pencil = button("pencil", tr("编辑贴图", "Edit pinned image"), #selector(editPin))

  private func button(_ symbol: String, _ title: String, _ action: Selector) -> NSButton {
    let button = PinButton(
      image: NSImage(systemSymbolName: symbol, accessibilityDescription: title)!,
      target: self, action: action)
    button.toolTip = title
    button.setAccessibilityLabel(title)
    button.imageScaling = .scaleProportionallyDown
    if #available(macOS 26, *) {
      button.bezelStyle = .glass
      button.imagePosition = .imageOnly
      button.controlSize = .small
    } else {
      button.isBordered = false
      button.contentTintColor = .white
      button.wantsLayer = true
      button.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.72).cgColor
    }
    addSubview(button)
    return button
  }
  @objc private func dismissPin() { close?() }
  @objc private func editPin() { edit?() }
  override func layout() {
    super.layout()
    let r = imageRect
    // Stack the buttons on narrow vertical pins and keep both reachable at minimum zoom.
    let vertical = r.width < 68 && r.height > r.width
    let length = vertical ? r.height : r.width
    let depth = vertical ? r.width : r.height
    let inset = min(6, floor(min(length, depth) / 10))
    let gap: CGFloat = length < 60 ? 2 : 4
    let side = max(0, min(26, depth - 2 * inset, floor((length - 2 * inset - gap) / 2)))
    for (i, button) in [unpin, pencil].enumerated() {
      let offset = CGFloat(i) * (side + gap)
      let top = inset + (vertical ? offset : 0)
      button.frame = CGRect(
        x: r.maxX - inset - side - (vertical ? 0 : offset),
        y: isFlipped ? r.minY + top : r.maxY - top - side, width: side, height: side)
      if !button.isBordered { button.layer?.cornerRadius = side / 2 }
    }
  }
  override func hitTest(_ point: NSPoint) -> NSView? {
    let local = convert(point, from: superview)
    for button in [unpin, pencil] where !button.isHidden && button.frame.contains(local) {
      return button
    }
    if effectiveHaloInset > 0, !imageRect.insetBy(dx: -3, dy: -3).contains(local) {
      return nil
    }
    return bounds.contains(local) ? self : nil
  }
  private static let haloPlate: NSImage? = {
    let inset = PinnedImage.defaultHaloInset
    let inner: CGFloat = 24
    let side = inner + inset * 2
    let size = CGSize(width: side, height: side)
    let img = NSImage(size: size)
    img.lockFocus()
    guard let c = NSGraphicsContext.current?.cgContext else {
      img.unlockFocus()
      return nil
    }
    let bounds = CGRect(origin: .zero, size: size)
    let r = CGRect(x: inset, y: inset, width: inner, height: inner)
    c.addRect(bounds)
    c.addRect(r)
    c.clip(using: .evenOdd)
    c.setFillColor(NSColor.white.cgColor)
    func cast(blur: CGFloat, drop: CGFloat, color: CGColor) {
      c.setShadow(offset: CGSize(width: 0, height: -drop), blur: blur, color: color)
      c.fill(r)
    }
    cast(
      blur: 15, drop: 0,
      color: NSColor(srgbRed: 0.56, green: 0.44, blue: 1.0, alpha: 0.62).cgColor)
    cast(
      blur: 6, drop: 0,
      color: NSColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 0.80).cgColor)
    cast(
      blur: 11, drop: 2,
      color: NSColor(calibratedWhite: 0, alpha: 0.36).cgColor)
    c.setShadow(offset: .zero, blur: 0, color: nil)
    c.setLineWidth(1)
    c.setStrokeColor(NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.92).cgColor)
    c.stroke(r.insetBy(dx: -0.5, dy: -0.5))
    c.setStrokeColor(NSColor(srgbRed: 0.48, green: 0.36, blue: 0.95, alpha: 0.58).cgColor)
    c.stroke(r.insetBy(dx: -1.5, dy: -1.5))
    img.unlockFocus()
    return img
  }()
  private var isLiveZooming = false
  private var zoomSettleWork: DispatchWorkItem?

  override func draw(_ dirtyRect: NSRect) {
    let r = imageRect
    guard !r.isEmpty, let c = NSGraphicsContext.current?.cgContext else { return }
    if effectiveHaloInset > 0 {
      if let plate = Self.haloPlate {
        // Draw pre-baked 9-part luminous halo in <0.05ms instead of 3 full Gaussian blurs per frame.
        let cap = PinnedImage.defaultHaloInset
        let outer = r.insetBy(dx: -cap, dy: -cap)
        let pSize = plate.size
        let mid = pSize.width - 2 * cap
        func slice(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> NSRect {
          NSRect(x: x, y: y, width: w, height: h)
        }
        let sBL = slice(0, 0, cap, cap), sB = slice(cap, 0, mid, cap), sBR = slice(cap + mid, 0, cap, cap)
        let sL = slice(0, cap, cap, mid), sR = slice(cap + mid, cap, cap, mid)
        let sTL = slice(0, cap + mid, cap, cap), sT = slice(cap, cap + mid, mid, cap), sTR = slice(cap + mid, cap + mid, cap, cap)
        let iw = r.width, ih = r.height
        plate.draw(in: slice(outer.minX, outer.minY, cap, cap), from: sBL, operation: .sourceOver, fraction: 1)
        plate.draw(in: slice(r.minX, outer.minY, iw, cap), from: sB, operation: .sourceOver, fraction: 1)
        plate.draw(in: slice(r.maxX, outer.minY, cap, cap), from: sBR, operation: .sourceOver, fraction: 1)
        plate.draw(in: slice(outer.minX, r.minY, cap, ih), from: sL, operation: .sourceOver, fraction: 1)
        plate.draw(in: slice(r.maxX, r.minY, cap, ih), from: sR, operation: .sourceOver, fraction: 1)
        plate.draw(in: slice(outer.minX, r.maxY, cap, cap), from: sTL, operation: .sourceOver, fraction: 1)
        plate.draw(in: slice(r.minX, r.maxY, iw, cap), from: sT, operation: .sourceOver, fraction: 1)
        plate.draw(in: slice(r.maxX, r.maxY, cap, cap), from: sTR, operation: .sourceOver, fraction: 1)
      }
    }
    if let pixels {
      c.saveGState()
      c.interpolationQuality = isLiveZooming ? .low : .high
      c.draw(pixels, in: r)
      c.restoreGState()
    } else if let image {
      image.draw(in: r)
    }
  }
  override var mouseDownCanMoveWindow: Bool { true }
  override func mouseDown(with event: NSEvent) {
    guard !event.modifierFlags.contains(.control) else { return }
    window?.performDrag(with: event)
  }
  override func rightMouseDown(with event: NSEvent) {}
  // Keep a continuous scale instead of repeatedly multiplying a frame
  // rounded by the window server. Small trackpad movements then accumulate.
  private var scale: CGFloat = 1
  static func zoomFrame(_ frame: CGRect, size: CGSize, anchor: CGPoint) -> CGRect {
    let x = min(1, max(0, (anchor.x - frame.minX) / frame.width))
    let y = min(1, max(0, (anchor.y - frame.minY) / frame.height))
    return CGRect(
      x: (frame.minX + x * (frame.width - size.width)).rounded(),
      y: (frame.minY + y * (frame.height - size.height)).rounded(),
      width: size.width, height: size.height)
  }
  override func scrollWheel(with event: NSEvent) {
    guard let window, let image, event.momentumPhase.isEmpty else { return }
    let precise = event.hasPreciseScrollingDeltas
    let amount = event.scrollingDeltaY
    if event.modifierFlags.contains(.option) {
      let delta = amount * (precise ? 0.003 : 0.025)
      window.alphaValue = min(1, max(0.2, window.alphaValue + min(0.08, max(-0.08, delta))))
    } else {
      let delta = amount * (precise ? 0.002 : 0.016)
      let base = image.size
      let minScale = min(1, 24 / min(base.width, base.height))
      let maxScale = max(1, 5000 / max(base.width, base.height))
      scale = min(maxScale, max(minScale, scale * exp(min(0.055, max(-0.055, delta)))))
      let pad = 2 * haloInset
      let size = CGSize(
        width: max(28, (base.width * scale).rounded()) + pad,
        height: max(28, (base.height * scale).rounded()) + pad)
      guard window.frame.size != size else { return }
      isLiveZooming = true
      zoomSettleWork?.cancel()
      let settle = DispatchWorkItem { [weak self] in
        self?.isLiveZooming = false
        self?.needsDisplay = true
      }
      zoomSettleWork = settle
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: settle)
      let point = window.convertPoint(toScreen: event.locationInWindow)
      window.setFrame(Self.zoomFrame(window.frame, size: size, anchor: point), display: false)
      needsDisplay = true
    }
  }
  override func magnify(with event: NSEvent) {
    guard let window, let image else { return }
    let base = image.size
    let minScale = min(1, 24 / min(base.width, base.height))
    let maxScale = max(1, 5000 / max(base.width, base.height))
    scale = min(maxScale, max(minScale, scale * (1 + event.magnification)))
    let pad = 2 * haloInset
    let size = CGSize(
      width: max(28, (base.width * scale).rounded()) + pad,
      height: max(28, (base.height * scale).rounded()) + pad)
    guard window.frame.size != size else { return }
    isLiveZooming = true
    zoomSettleWork?.cancel()
    let settle = DispatchWorkItem { [weak self] in
      self?.isLiveZooming = false
      self?.needsDisplay = true
    }
    zoomSettleWork = settle
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: settle)
    let point = window.convertPoint(toScreen: event.locationInWindow)
    window.setFrame(Self.zoomFrame(window.frame, size: size, anchor: point), display: false)
    needsDisplay = true
  }
}

enum ExportSettings {
  static var directory: URL? {
    let path = UserDefaults.standard.string(forKey: "directory") ?? ""
    return path.isEmpty ? nil : URL(fileURLWithPath: path, isDirectory: true)
  }
  private static let filenameFormatter: DateFormatter = {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.dateFormat = "yyyy-MM-dd HH.mm.ss"
    return f
  }()
  static func filename(at date: Date = .now, defaults: UserDefaults = .standard) -> String {
    let raw = defaults.string(forKey: "prefix") ?? ""
    let clean = raw.components(
      separatedBy: CharacterSet(charactersIn: "/:").union(.controlCharacters)
    )
    .joined(separator: "-").trimmingCharacters(
      in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: ".")))
    return "\(clean.isEmpty ? ShotBrand.name : String(clean.prefix(40))) \(filenameFormatter.string(from: date)).png"
  }
}
