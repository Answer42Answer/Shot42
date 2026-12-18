import SwiftUI

enum Output { case capture, copy, save, pin, cancel, scroll }

final class Controls: ObservableObject {
  @Published var tool: Tool = .select
  @Published var color = 0
  @Published var size = 20
  @Published var selection: Tool?
  var editor = false
  var editingPin = false
  var change: (() -> Void)?
  var remove: (() -> Void)?
  var zoom: ((CGFloat) -> Void)?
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
  var history: ((Bool) -> Void)?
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

struct KeyButton: View {
  let icon: String
  let title: String
  var selected = false
  var primary = false
  var caption: String?
  let call: () -> Void
  @State private var hover = false
  @Environment(\.isEnabled) var enabled
  @Environment(\.accessibilityReduceMotion) var reduce
  var body: some View {
    Button(action: call) {
      HStack(spacing: 5) {
        Image(systemName: icon).font(.system(size: 14, weight: selected ? .semibold : .medium))
        if let caption { Text(caption).font(.callout.weight(.semibold)) }
      }
      .frame(width: caption == nil ? 31 : 68, height: 31)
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
      .contentShape(Capsule())
    }.buttonStyle(PressFeedback()).help(title).accessibilityLabel(Text(title)).onHover {
      hover = $0
    }
    .accessibilityAddTraits(selected ? .isSelected : [])
    .scaleEffect(hover && enabled && !reduce ? 1.07 : 1)
    .animation(reduce ? nil : .easeOut(duration: 0.13), value: hover)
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
    handle.image = NSImage(systemSymbolName: "line.3.horizontal", accessibilityDescription: "移动工具栏")
    handle.contentTintColor = .secondaryLabelColor
    handle.toolTip = "拖动移动"
    return handle
  }
  func updateNSView(_ nsView: Handle, context: Context) {}
}

private struct ToolbarDivider: View {
  var body: some View { Divider().frame(height: 18).padding(.horizontal, 3) }
}

struct ShotActions: View {
  @ObservedObject var c: Controls
  @Environment(\.accessibilityReduceTransparency) private var solid
  @ViewBuilder var body: some View {
    if c.editor {
      buttons.padding(7).shotGlass(23, solid: solid)
        .shadow(color: .black.opacity(0.105), radius: 5, y: 2)
        .padding(10).fixedSize()
        .accessibilityElement(children: .contain).accessibilityLabel("截图操作")
    } else {
      buttons
    }
  }

  private var buttons: some View {
    HStack(spacing: 2) {
      if c.editor { PanelGrip().frame(width: 22, height: 30) }
      KeyButton(icon: "arrow.uturn.backward", title: "撤销  ⌘Z") { c.history?(false) }.disabled(
        !c.undo)
      KeyButton(icon: "arrow.uturn.forward", title: "重做  ⇧⌘Z") { c.history?(true) }.disabled(
        !c.redo)
      ToolbarDivider()
      if c.editor {
        Menu {
          Button("适合宽度    ⌘1") { c.zoom?(0) }
          Button("实际大小    ⌘0") { c.zoom?(1) }
          Button("放大    ⌘+") { c.zoom?(1.25) }
          Button("缩小    ⌘−") { c.zoom?(0.8) }
        } label: {
          Image(systemName: "magnifyingglass").frame(width: 26, height: 30)
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("缩放")
        .help("缩放")
      }
      if c.scroll {
        KeyButton(
          icon: "arrow.up.and.down.square",
          title: c.hasMarks ? "撤销全部标注后可截长图" : "在原截图范围内继续滚动截图",
          caption: c.editor && !c.compact ? "长图" : nil
        ) { c.action?(.scroll) }.disabled(c.hasMarks)
      }
      KeyButton(
        icon: c.editingPin ? "pin.fill" : "pin",
        title: c.editingPin ? "更新贴图并贴回原位" : "悬浮贴图",
        caption: c.editingPin ? "贴回" : nil
      ) { c.action?(.pin) }
      KeyButton(icon: "square.and.arrow.down", title: "保存  ⌘S") { c.action?(.save) }
      if c.editor { ToolbarDivider() }
      KeyButton(icon: "xmark", title: c.editingPin ? "取消编辑并恢复原贴图  Esc" : "取消  Esc") {
        c.action?(.cancel)
      }
      KeyButton(
        icon: "doc.on.doc", title: c.editingPin ? "更新贴图并复制  ↩" : (c.editor ? "完成并复制  ↩" : "复制  ↩"),
        primary: true,
        caption: c.editor ? "完成" : (c.compact ? nil : "复制")
      ) {
        c.action?(.copy)
      }
    }
  }
}

struct Toolbar: View {
  @ObservedObject var c: Controls
  @AppStorage("mode") var mode = 0
  @AppStorage("light") var light = false
  @AppStorage("pad") var pad = 4
  @AppStorage("step") var step = 12
  @AppStorage("palette") var palette = Palette.surround.rawValue
  @Environment(\.accessibilityReduceMotion) var reduce
  @Environment(\.accessibilityReduceTransparency) var solid
  var animation: Animation? { reduce ? nil : .spring(response: 0.26, dampingFraction: 0.85) }
  var tools: some View {
    HStack(spacing: 2) {
      ForEach(Tool.allCases, id: \.self) { t in
        let title = c.editor && t == .select ? "选择标注或拖动图片移动窗口" : t.title
        if t == .mask { ToolbarDivider() }
        KeyButton(
          icon: t.symbol, title: title + "  " + t.key.uppercased(), selected: c.active == t
        ) {
          c.select?(t)
        }
      }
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
      if c.editor {
        tools.padding(7).shotGlass(23, solid: solid)
          .accessibilityElement(children: .contain).accessibilityLabel("标注工具")
      } else if c.compact {
        VStack(spacing: 6) {
          tools.padding(6).shotGlass(22, solid: solid)
          ShotActions(c: c).padding(6).shotGlass(22, solid: solid)
        }
      } else {
        HStack(spacing: 10) {
          tools.padding(7).shotGlass(23, solid: solid)
          ShotActions(c: c).padding(7).shotGlass(23, solid: solid)
        }
      }
      if c.active != .select {
        HStack(spacing: c.editor ? 5 : 9) {
          if c.active == .mask {
            Image(systemName: "lock.shield.fill").foregroundStyle(irisInk).help("输出时覆盖选区内的原始像素")
            ForEach(Mode.allCases, id: \.rawValue) { m in
              Button {
                mode = m.rawValue
              } label: {
                HStack(spacing: c.editor ? 3 : 5) {
                  if !c.compact {
                    TextureSwatch(mode: m, palette: palette, light: light)
                  }
                  Text(m.label).font(
                    .system(size: 12, weight: mode == m.rawValue ? .semibold : .regular))
                }
                .padding(.horizontal, c.editor || c.compact ? 4 : 7).frame(height: 27)
                .background(mode == m.rawValue ? irisInk.opacity(0.14) : .clear, in: Capsule())
                .contentShape(Capsule())
              }.buttonStyle(PressFeedback())
                .accessibilityAddTraits(mode == m.rawValue ? .isSelected : [])
            }
            ToolbarDivider()
            Menu {
              Picker("配色", selection: $palette) {
                ForEach(Palette.allCases, id: \.rawValue) { Text($0.name).tag($0.rawValue) }
              }
              Toggle("浅色纹理", isOn: $light)
              Picker("保护边距", selection: $pad) {
                ForEach(Array(Set([0, 2, 4, 8, 12, pad])).sorted(), id: \.self) {
                  Text("\($0) pt").tag($0)
                }
              }
              Picker("纹理尺寸", selection: $step) {
                ForEach(Array(Set([4, 8, 12, 16, 24, 32, step])).sorted(), id: \.self) {
                  Text("\($0) px").tag($0)
                }
              }
            } label: {
              HStack(spacing: 4) {
                Image(systemName: "slider.horizontal.3").frame(minWidth: 26, minHeight: 27)
                if !c.compact && !c.editor { Text("边距 \(pad) pt").font(.caption).monospacedDigit() }
              }
            }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
              .accessibilityLabel("打码设置").help("保护边距 \(pad) pt · 调整最近绘制的遮挡。缩小边距仅影响后续绘制。")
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
                Text(["红", "橙", "绿", "蓝", "紫", "白", "黑"][i]))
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
                }.buttonStyle(.plain).help("粗细 \(w)")
              }
            }
            if c.selection != nil {
              ToolbarDivider()
              KeyButton(icon: "trash", title: "删除标注  ⌫") { c.remove?() }
            }
          }
        }.padding(.horizontal, 13).frame(height: 39).shotGlass(20, solid: solid)
          .transition(
            reduce ? .identity : .opacity.combined(with: .scale(scale: 0.94, anchor: .top)))
      }
    }.padding(.top, c.editor ? 3 : 0)
      .animation(animation, value: c.active).animation(animation, value: mode)
      .onChange(of: palette) { _, _ in c.updateMask?() }
      .onChange(of: mode) { _, _ in c.updateMask?() }
      .onChange(of: pad) { _, _ in c.updateMask?() }
      .onChange(of: light) { _, _ in c.updateMask?() }
      .onChange(of: step) { _, _ in c.updateMask?() }
      .shadow(color: .black.opacity(0.105), radius: 5, y: 2)
      .padding(10).fixedSize()
      .frame(maxHeight: c.editor ? .infinity : nil, alignment: .top)
  }
}
