import SwiftUI
import UniformTypeIdentifiers

struct SafeImage {
  let image: CGImage
  let png: Data
  init(source: CGImage, crop: CGRect, scale: CGFloat, marks: [Mark]) throws {
    let image = try Raster.render(source, crop: crop, scale: scale, marks: marks)
    self.image = image
    self.png = try Raster.png(image)
  }
  @MainActor func copy(to p: NSPasteboard = .general) throws {
    p.clearContents()
    guard p.setData(png, forType: .png) else { throw ShotError.paste }
  }
  func provider() -> NSItemProvider {
    let item = NSItemProvider()
    item.suggestedName = "Safe Shot.png"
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
struct QuickView: View {
  let safe: SafeImage
  let title: String
  let perform: (String) -> Void
  let hover: (Bool) -> Void
  @Environment(\.accessibilityReduceMotion) var reduce
  @Environment(\.accessibilityReduceTransparency) var solid
  @State private var appear = false
  var body: some View {
    VStack(spacing: 6) {
      Image(decorative: safe.image, scale: 2).resizable().scaledToFit().frame(
        width: 244, height: 126
      )
      .background(.black.opacity(0.09), in: RoundedRectangle(cornerRadius: 13))
      .clipShape(RoundedRectangle(cornerRadius: 13)).contentShape(Rectangle())
      .onTapGesture { perform("edit") }
      .onDrag { safe.provider() }.help("点击继续编辑，拖动分享 PNG")
      HStack(spacing: 2) {
        Image(systemName: "checkmark.circle.fill").foregroundStyle(iris)
        Text(title).font(.caption.bold())
        Spacer()
        KeyButton(icon: "doc.on.doc", title: "复制") { perform("copy") }
        KeyButton(icon: "pencil", title: "编辑") { perform("edit") }
        KeyButton(icon: "pin", title: "贴图") { perform("pin") }
        KeyButton(icon: "square.and.arrow.down", title: "另存为") { perform("save") }
        KeyButton(icon: "xmark", title: "关闭") { perform("close") }
      }.padding(.leading, 4).frame(width: 244)
    }.padding(10).shotGlass(23, solid: solid).padding(10)
      .scaleEffect(appear || reduce ? 1 : 0.93, anchor: .bottomTrailing)
      .opacity(appear ? 1 : 0)
      .onAppear { withAnimation(reduce ? nil : .easeOut(duration: 0.18)) { appear = true } }
      .onHover(perform: hover)
  }
}
final class PinnedImage: NSImageView {
  var close: (() -> Void)?
  override var mouseDownCanMoveWindow: Bool { true }
  override func mouseDown(with event: NSEvent) {
    if event.clickCount == 2 { close?() } else { window?.performDrag(with: event) }
  }
  override func rightMouseDown(with event: NSEvent) { close?() }
  override func scrollWheel(with event: NSEvent) {
    guard let window = window else { return }
    if event.modifierFlags.contains(.option) {
      window.alphaValue = min(1, max(0.2, window.alphaValue + event.scrollingDeltaY * 0.01))
    } else {
      let old = window.frame
      let f = exp(min(0.14, max(-0.14, event.scrollingDeltaY * 0.01)))
      let w = old.width * f
      let h = old.height * f
      guard min(w, h) > 20, max(w, h) < 5000 else { return }
      window.setFrame(
        CGRect(x: old.midX - w / 2, y: old.midY - h / 2, width: w, height: h), display: true)
    }
  }
}

enum ExportSettings {
  static var directory: URL? {
    let path = UserDefaults.standard.string(forKey: "directory") ?? ""
    return path.isEmpty ? nil : URL(fileURLWithPath: path, isDirectory: true)
  }
  static func filename(at date: Date = .now) -> String {
    let raw = UserDefaults.standard.string(forKey: "prefix") ?? ""
    let clean = raw.components(
      separatedBy: CharacterSet(charactersIn: "/:").union(.controlCharacters)
    )
    .joined(separator: "-").trimmingCharacters(
      in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: ".")))
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.dateFormat = "yyyy-MM-dd HH.mm.ss"
    return "\(clean.isEmpty ? "Safe Shot" : String(clean.prefix(40))) \(f.string(from:date)).png"
  }
}
