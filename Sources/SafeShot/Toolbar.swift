import SwiftUI

enum Output { case capture, copy, save, pin, cancel, scroll }

final class Controls: ObservableObject {
  @Published var tool: Tool = .select
  @Published var watermark = Watermark.current { didSet { redraw?() } }
  var redraw: (() -> Void)?
  @Published var color = 0
  @Published var size = 20
  @Published var selection: Tool?
  var editor = false
  var editingPin = false
  var change: (() -> Void)?
  var remove: (() -> Void)?
  var active: Tool { selection ?? tool }
  init() { loadDefaults() }
  func loadDefaults() {
    let d = UserDefaults.standard
    color = max(0, min(inks.count - 1, d.integer(forKey: "ink")))
    let value = d.integer(forKey: "weight")
    weight = [2, 3, 5, 8].contains(value) ? value : 3
    size = max(10, min(120, d.object(forKey: "fontSize") as? Int ?? 20))
  }
  func persist() {
    let d = UserDefaults.standard
    d.set(color, forKey: "ink")
    d.set(weight, forKey: "weight")
    d.set(size, forKey: "fontSize")
  }
  @Published var weight = 3
  @Published var undo = false
  @Published var redo = false
  @Published var scroll = false
  @Published var hasMarks = false
  @Published var compact = false
  @Published var masks = 0
  var action: ((Output) -> Void)?
  var select: ((Tool) -> Void)?
  var updateMask: (() -> Void)?
  let inks: [NSColor] = [
    // Annotation colors are image data. Don't resolve them from the active UI appearance.
    NSColor(srgbRed: 0.98, green: 0.22, blue: 0.29, alpha: 1),
    NSColor(srgbRed: 1, green: 0.58, blue: 0.04, alpha: 1),
    NSColor(srgbRed: 0.14, green: 0.74, blue: 0.33, alpha: 1),
    NSColor(srgbRed: 0.03, green: 0.48, blue: 0.98, alpha: 1),
    NSColor(srgbRed: 0.65, green: 0.29, blue: 0.88, alpha: 1), .white, .black,
  ]
}
struct PressFeedback: ButtonStyle {
  @Environment(\.isEnabled) private var enabled
  @Environment(\.accessibilityReduceMotion) private var reduce
  func makeBody(configuration: Configuration) -> some View {
    configuration.label.opacity(enabled ? (configuration.isPressed ? 0.72 : 1) : 0.32)
      .scaleEffect(configuration.isPressed && !reduce ? 0.91 : 1)
      .animation(reduce ? nil : .easeOut(duration: 0.09), value: configuration.isPressed)
  }
}

struct KeyButton<Icon: View>: View {
  @ViewBuilder let icon: () -> Icon
  let title: String
  var selected = false
  var primary = false
  var compact = false
  let call: () -> Void
  @State private var hover = false
  @Environment(\.isEnabled) var enabled
  @Environment(\.accessibilityReduceMotion) var reduce
  var body: some View {
    Button(action: call) {
      icon()
        .font(.system(size: compact ? 13 : 14, weight: selected ? .semibold : .medium))
        .frame(width: compact ? 22 : 30, height: compact ? 22 : 30)
        .foregroundStyle(primary ? Color.white : selected ? irisInk : Color.primary)
        .background(
          primary
            ? iris
            : selected ? irisInk.opacity(0.16) : Color.primary.opacity(hover && enabled ? 0.10 : 0),
          in: Capsule()
        )
        .overlay {
          if selected { Circle().strokeBorder(irisInk.opacity(0.44), lineWidth: 1) }
        }
        .frame(height: 31)
        .contentShape(Rectangle())
    }.buttonStyle(PressFeedback()).help(title).accessibilityLabel(Text(title)).onHover {
      hover = $0
    }
    .accessibilityAddTraits(selected ? .isSelected : [])
    .scaleEffect(hover && enabled && !reduce ? 1.07 : 1)
    .animation(reduce ? nil : .easeOut(duration: 0.13), value: hover)
  }
}
extension KeyButton where Icon == Image {
  init(
    icon: String, title: String, selected: Bool = false, primary: Bool = false,
    compact: Bool = false, call: @escaping () -> Void
  ) {
    self.init(
      icon: { Image(systemName: icon) }, title: title, selected: selected,
      primary: primary, compact: compact, call: call)
  }
}

// A broad chisel nib and a swath of ink distinguish the marker from the fine pen.
private struct HighlighterIcon: View {
  var body: some View {
    ZStack {
      RoundedRectangle(cornerRadius: 1)
        .fill(Color(red: 1, green: 0.81, blue: 0.05))
        .frame(width: 14, height: 3.5).offset(x: -3, y: 8)
      Path { p in
        p.move(to: CGPoint(x: 5.5, y: 10))
        p.addLine(to: CGPoint(x: 14, y: 1.5))
        p.addQuadCurve(to: CGPoint(x: 16, y: 1.5), control: CGPoint(x: 15, y: 0.5))
        p.addLine(to: CGPoint(x: 18.5, y: 4))
        p.addQuadCurve(to: CGPoint(x: 18.5, y: 6), control: CGPoint(x: 19.5, y: 5))
        p.addLine(to: CGPoint(x: 10, y: 14.5))
        p.closeSubpath()
        p.move(to: CGPoint(x: 8, y: 7.5))
        p.addLine(to: CGPoint(x: 12.5, y: 12))
      }.stroke(style: StrokeStyle(lineWidth: 1.5, lineJoin: .round))
      Path { p in
        p.move(to: CGPoint(x: 6.25, y: 10.5))
        p.addLine(to: CGPoint(x: 9.5, y: 13.75))
        p.addLine(to: CGPoint(x: 7.5, y: 15.75))
        p.addLine(to: CGPoint(x: 2, y: 15.75))
        p.addLine(to: CGPoint(x: 5, y: 12.75))
        p.closeSubpath()
      }.fill()
    }.frame(width: 20, height: 20).accessibilityHidden(true)
  }
}

private struct TextureSwatch: View {
  let mode: Mode
  let palette: Int
  let light: Bool
  var body: some View {
    let mask = Mask(
      mode: mode, step: 5, pad: 0, light: light, seed: 381,
      palette: Palette(rawValue: palette) ?? .surround)
    if let r = try? Raster(34, 34),
      (try? r.cover(CGRect(x: 0, y: 0, width: 34, height: 34), mask)) != nil,
      let image = try? r.image()
    {
      Image(decorative: image, scale: 2).interpolation(.none)
        .clipShape(RoundedRectangle(cornerRadius: 5))
        .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(.primary.opacity(0.2)))
    }
  }
}

struct PanelGrip: NSViewRepresentable {
  final class Handle: NSImageView {
    override func mouseDown(with event: NSEvent) { window?.performDrag(with: event) }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
  }
  func makeNSView(context: Context) -> Handle {
    let handle = Handle()
    handle.image = NSImage(systemSymbolName: "line.3.horizontal", accessibilityDescription: tr("移动工具栏", "Move toolbar"))
    handle.contentTintColor = .secondaryLabelColor
    handle.toolTip = tr("拖动移动", "Drag to move")
    return handle
  }
  func updateNSView(_ nsView: Handle, context: Context) {}
}

private struct ToolbarDivider: View {
  var body: some View { Divider().frame(height: 18).padding(.horizontal, 3) }
}

struct Toolbar: View {
  @ObservedObject var c: Controls
  @State private var stampPanel = false
  @AppStorage(Language.key) private var language = "zh-Hans"
  @AppStorage("mode") var mode = 0
  @AppStorage("light") var light = false
  @AppStorage("pad") var pad = 4
  @AppStorage("step") var step = 12
  @AppStorage("palette") var palette = Palette.surround.rawValue
  @Environment(\.accessibilityReduceMotion) var reduce
  @Environment(\.accessibilityReduceTransparency) var solid
  var animation: Animation? { reduce ? nil : .spring(response: 0.26, dampingFraction: 0.85) }
  var tools: some View {
    HStack(spacing: c.compact ? 0 : 1) {
      ForEach(Tool.allCases, id: \.self) { t in
        let title =
          t == .select
          ? (c.editor ? tr("选择标注或拖动图片移动窗口", "Select an annotation or drag the image to move") : tr("拖动选区或选择标注", "Drag selection or select an annotation")) : t.title
        KeyButton(
          icon: {
            if t == .highlight { HighlighterIcon() } else { Image(systemName: t.symbol) }
          },
          title: title + "  " + t.key.uppercased(), selected: c.active == t, compact: c.compact
        ) { c.select?(t) }
      }
      KeyButton(icon: "seal", title: tr("水印", "Watermark"), selected: c.watermark.enabled, compact: c.compact) {
        stampPanel.toggle()
      }
      .popover(isPresented: $stampPanel, arrowEdge: .bottom) {
        ScrollView {
          VStack(alignment: .leading, spacing: 12) {
            WatermarkForm(value: $c.watermark)
            Button(tr("完成", "Done")) { stampPanel = false }
              .disabled(c.watermark.enabled && !c.watermark.valid)
          }.padding().frame(width:320)
        }.frame(width:330,height:410)
      }
      ToolbarDivider()
      if c.scroll {
        KeyButton(
          icon: "arrow.up.and.down.square",
          title: c.hasMarks ? tr("撤销全部标注后可截长图", "Undo annotations to capture a long image") : tr("长图 · 在选区内继续滚动截图", "Scroll capture · Continue scrolling in the selection"),
          compact: c.compact
        ) { c.action?(.scroll) }.disabled(c.hasMarks)
      }
      KeyButton(
        icon: c.editingPin ? "pin.fill" : "pin",
        title: c.editingPin ? tr("更新贴图并贴回原位", "Update pin in place") : tr("悬浮贴图", "Pin to screen"), compact: c.compact
      ) { c.action?(.pin) }
      KeyButton(icon: "square.and.arrow.down", title: tr("保存  ⌘S", "Save  ⌘S"), compact: c.compact) {
        c.action?(.save)
      }
      KeyButton(
        icon: "xmark", title: c.editingPin ? tr("取消编辑并恢复原贴图  Esc", "Cancel and restore pin  Esc") : tr("关闭  Esc", "Close  Esc"), compact: c.compact
      ) { c.action?(.cancel) }
      KeyButton(
        icon: "checkmark", title: c.editingPin ? tr("更新贴图并复制  ↩", "Update pin and copy  ↩") : tr("完成并复制  ↩", "Done and copy  ↩"),
        primary: true, compact: c.compact
      ) { c.action?(.copy) }
    }
  }
  @ViewBuilder var body: some View {
    if #available(macOS 26, *) {
      GlassEffectContainer(spacing: 6) { content }
    } else {
      content
    }
  }
  var content: some View {
    VStack(spacing: 7) {
      tools.padding(7).shotGlass(23, solid: solid)
        .accessibilityElement(children: .contain).accessibilityLabel(tr("标注和截图操作", "Annotations and capture actions"))
      if c.active != .select {
        HStack(spacing: 5) {
          if c.active == .mask {
            Image(systemName: "lock.shield.fill").foregroundStyle(irisInk).help(tr("输出时覆盖选区内的原始像素", "Replace original pixels in the selected area on export"))
            ForEach(Mode.allCases, id: \.rawValue) { m in
              Button {
                mode = m.rawValue
              } label: {
                TextureSwatch(mode: m, palette: palette, light: light)
                  .frame(width: 29, height: 29)
                  .background(mode == m.rawValue ? irisInk.opacity(0.14) : .clear, in: Circle())
                  .overlay {
                    if mode == m.rawValue { Circle().strokeBorder(irisInk, lineWidth: 1) }
                  }
                  .contentShape(Rectangle())
              }.buttonStyle(PressFeedback())
                .help(m.label).accessibilityLabel(Text(m.label))
                .accessibilityAddTraits(mode == m.rawValue ? .isSelected : [])
            }
            ToolbarDivider()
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
              Image(systemName: "slider.horizontal.3").frame(minWidth: 26, minHeight: 27)
            }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
              .accessibilityLabel(tr("打码设置", "Redaction settings")).help(tr("保护边距 \(pad) pt · 调整最近绘制的遮挡。缩小边距仅影响后续绘制。", "Margin \(pad) pt · Adjust the last mask. Smaller margins apply only to future masks."))
          } else {
            ForEach(c.inks.indices, id: \.self) { i in
              Button {
                c.color = i
                c.change?()
              } label: {
                Circle().fill(Color(nsColor: c.inks[i])).frame(width: 16, height: 16)
                  .overlay(Circle().stroke(Color.gray.opacity(0.5)))
                  .padding(3).overlay(
                    Circle().stroke(c.color == i ? Color.primary : .clear, lineWidth: 1.5))
              }.buttonStyle(.plain).accessibilityLabel(
                Text([tr("红", "Red"), tr("橙", "Orange"), tr("绿", "Green"), tr("蓝", "Blue"), tr("紫", "Purple"), tr("白", "White"), tr("黑", "Black")][i]))
            }
            if c.active == .text || c.active == .number {
              ToolbarDivider()
              Menu {
                ForEach(
                  Array(Set([10, 12, 14, 16, 18, 20, 24, 28, 32, 40, 48, 64, 80, c.size])).sorted(),
                  id: \.self
                ) { value in
                  Button("\(value) pt") {
                    c.size = value
                    c.change?()
                  }
                }
              } label: {
                Text("\(c.size) pt").monospacedDigit()
              }.fixedSize()
            } else if c.active != .highlight {
              ToolbarDivider()
              ForEach([2, 3, 5, 8], id: \.self) { w in
                Button {
                  c.weight = w
                  c.change?()
                } label: {
                  Circle().frame(width: CGFloat(w) + 2, height: CGFloat(w) + 2).frame(
                    width: 20, height: 20
                  )
                  .background(c.weight == w ? iris.opacity(0.22) : .clear, in: Circle())
                }.buttonStyle(.plain).help(tr("粗细 \(w)", "Width \(w)"))
              }
            }
            if c.selection != nil {
              ToolbarDivider()
              KeyButton(icon: "trash", title: tr("删除标注  ⌫", "Delete annotation  ⌫")) { c.remove?() }
            }
          }
        }.padding(.horizontal, 13).frame(height: 39).shotGlass(20, solid: solid)
          .transition(
            reduce ? .identity : .opacity.combined(with: .scale(scale: 0.94, anchor: .top)))
      }
    }.padding(.top, 3)
      .environment(\.locale, Locale(identifier: language))
      .animation(animation, value: c.active).animation(animation, value: mode)
      .onChange(of: palette) { _, _ in c.updateMask?() }
      .onChange(of: mode) { _, _ in c.updateMask?() }
      .onChange(of: pad) { _, _ in c.updateMask?() }
      .onChange(of: light) { _, _ in c.updateMask?() }
      .onChange(of: step) { _, _ in c.updateMask?() }
      .shadow(color: .black.opacity(0.105), radius: 5, y: 2)
      .padding(10).fixedSize()
      .frame(maxHeight: .infinity, alignment: .top)
  }
}
