import SwiftUI

enum Output { case copy, save, pin, cancel, scroll }

final class Controls: ObservableObject {
  @Published var tool: Tool = .select
  @Published var color = 0
  @Published var weight = 3
  @Published var undo = false
  @Published var redo = false
  @Published var scroll = false
  @Published var compact = false
  @Published var masks = 0
  var action: ((Output) -> Void)?
  var select: ((Tool) -> Void)?
  var updateMask: (() -> Void)?
  var history: ((Bool) -> Void)?
  let inks: [NSColor] = [
    NSColor(srgbRed: 0.98, green: 0.22, blue: 0.29, alpha: 1), .systemOrange, .systemGreen,
    .systemBlue, .systemPurple, .white, .black,
  ]
}
struct KeyButton: View {
  let icon: String
  let title: String
  var selected = false
  var primary = false
  let call: () -> Void
  @State private var hover = false
  @Environment(\.accessibilityReduceMotion) var reduce
  var body: some View {
    Button(action: call) {
      Image(systemName: icon).font(.system(size: 14, weight: .medium)).frame(width: 31, height: 31)
        .foregroundStyle(primary || selected ? Color.white : Color.primary)
        .background(
          primary || selected ? iris : Color.primary.opacity(hover ? 0.10 : 0), in: Circle()
        )
        .contentShape(Circle())
    }.buttonStyle(.plain).help(title).accessibilityLabel(Text(title)).onHover { hover = $0 }
      .scaleEffect(hover && !reduce ? 1.07 : 1)
      .animation(reduce ? nil : .easeOut(duration: 0.13), value: hover)
  }
}
struct Toolbar: View {
  @ObservedObject var c: Controls
  @AppStorage("mode") var mode = 0
  @AppStorage("light") var light = false
  @AppStorage("pad") var pad = 4
  @AppStorage("step") var step = 12
  @Environment(\.accessibilityReduceMotion) var reduce
  @Environment(\.accessibilityReduceTransparency) var solid
  var animation: Animation? { reduce ? nil : .spring(response: 0.26, dampingFraction: 0.85) }
  var rule: some View { Divider().frame(height: 18).padding(.horizontal, 3) }
  var tools: some View {
    HStack(spacing: 2) {
      ForEach(Tool.allCases, id: \.self) { t in
        KeyButton(icon: t.symbol, title: t.title + "  " + t.key.uppercased(), selected: c.tool == t)
        {
          c.select?(t)
        }
      }
    }
  }
  var actions: some View {
    HStack(spacing: 2) {
      KeyButton(icon: "arrow.uturn.backward", title: "撤销  ⌘Z") { c.history?(false) }.disabled(
        !c.undo)
      KeyButton(icon: "arrow.uturn.forward", title: "重做  ⇧⌘Z") { c.history?(true) }.disabled(
        !c.redo)
      rule
      if c.scroll {
        KeyButton(icon: "arrow.up.and.down.square", title: "滚动长截图") { c.action?(.scroll) }
      }
      KeyButton(icon: "pin", title: "悬浮贴图") { c.action?(.pin) }
      KeyButton(icon: "square.and.arrow.down", title: "保存  ⌘S") { c.action?(.save) }
      KeyButton(icon: "xmark", title: "取消  Esc") { c.action?(.cancel) }
      KeyButton(icon: "doc.on.doc", title: "复制  ↩", primary: true) { c.action?(.copy) }
    }
  }
  var body: some View {
    VStack(spacing: 7) {
      Group {
        if c.compact {
          VStack(spacing: 4) {
            tools
            actions
          }
        } else {
          HStack(spacing: 2) {
            tools
            rule
            actions
          }
        }
      }.padding(7).shotGlass(24, solid: solid)
      if c.tool != .select {
        HStack(spacing: 9) {
          if c.tool == .mask {
            Image(systemName: "lock.fill").foregroundStyle(iris).help("输出时覆盖选区内的原始像素")
            ForEach(Mode.allCases, id: \.rawValue) { m in
              Button(m.label) { mode = m.rawValue }
                .buttonStyle(.plain).font(.system(size: 12, weight: .medium))
                .padding(.horizontal, 5).padding(.vertical, 4)
                .background(mode == m.rawValue ? iris.opacity(0.18) : .clear, in: Capsule())
            }
            Menu {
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
              Image(systemName: "slider.horizontal.3")
            }.fixedSize().help("调整最近绘制的遮挡。缩小边距仅影响后续绘制。")
          } else {
            ForEach(c.inks.indices, id: \.self) { i in
              Button {
                c.color = i
              } label: {
                Circle().fill(Color(nsColor: c.inks[i])).frame(width: 16, height: 16)
                  .overlay(Circle().stroke(Color.gray.opacity(0.5)))
                  .padding(3).overlay(
                    Circle().stroke(c.color == i ? Color.primary : .clear, lineWidth: 1.5))
              }.buttonStyle(.plain).accessibilityLabel(
                Text(["红", "橙", "绿", "蓝", "紫", "白", "黑"][i]))
            }
            rule
            ForEach([2, 3, 5, 8], id: \.self) { w in
              Button {
                c.weight = w
              } label: {
                Circle().frame(width: CGFloat(w) + 2, height: CGFloat(w) + 2).frame(
                  width: 20, height: 20
                )
                .background(c.weight == w ? iris.opacity(0.22) : .clear, in: Circle())
              }.buttonStyle(.plain).help("粗细 \(w)")
            }
          }
        }.padding(.horizontal, 13).frame(height: 36).shotGlass(18, solid: solid)
          .transition(
            reduce ? .identity : .opacity.combined(with: .scale(scale: 0.94, anchor: .top)))
      }
    }.animation(animation, value: c.tool).animation(animation, value: mode)
      .onChange(of: mode) { _, _ in c.updateMask?() }
      .onChange(of: pad) { _, _ in c.updateMask?() }
      .onChange(of: light) { _, _ in c.updateMask?() }
      .onChange(of: step) { _, _ in c.updateMask?() }
      .shadow(color: .black.opacity(0.16), radius: 6, y: 3)
      .padding(10).fixedSize()
  }
}
