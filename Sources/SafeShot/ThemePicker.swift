import SwiftUI

struct ThemePicker: View {
  @AppStorage(ShotTheme.key) private var theme = ShotTheme.system
  @AppStorage(ShotMaterial.key) private var material = ShotMaterial.glass
  @Environment(\.accessibilityReduceTransparency) private var reduce
  private var modes: [ShotMaterial] {
    ShotMaterial.supportsGlass ? [.glass, .frost, .solid] : [.frost, .solid]
  }
  private var materialSelection: Binding<ShotMaterial> {
    Binding(get: { material.resolved(reduce: false) }, set: { material = $0 })
  }

  var body: some View {
    SettingsCard("外观", "circle.lefthalf.filled") {
      HStack(spacing: 16) {
        ForEach(ShotTheme.allCases) { item in
          ThemeOption(theme: item, selected: item == theme) { item.select() }
        }
      }.padding(.horizontal, 4).padding(.vertical, 6)
      VStack(alignment: .leading, spacing: 6) {
        HStack {
          Text("界面材质")
          Spacer()
          Picker("界面材质", selection: materialSelection) {
            ForEach(modes) { mode in Text(mode.title).tag(mode) }
          }.labelsHidden().pickerStyle(.segmented).fixedSize().disabled(reduce)
        }
        if reduce {
          Label("系统已启用「降低透明度」，界面使用不透明背景。", systemImage: "accessibility")
            .font(.callout).foregroundStyle(.secondary)
        }
      }
    }
  }
}

private struct ThemeOption: View {
  let theme: ShotTheme
  let selected: Bool
  let select: () -> Void
  @State private var hover = false
  @Environment(\.accessibilityReduceMotion) private var reduce
  var body: some View {
    Button(action: select) {
      VStack(spacing: 8) {
        ZStack {
          preview(dark: theme == .dark)
          if theme == .system {
            preview(dark: true).mask {
              GeometryReader { proxy in
                Rectangle().frame(width: proxy.size.width / 2).offset(x: proxy.size.width / 2)
              }
            }
          }
        }
        .frame(height: 77)
        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(
          RoundedRectangle(cornerRadius: 11, style: .continuous)
            .strokeBorder(.primary.opacity(0.09), lineWidth: 0.75)
        )
        .padding(3)
        .overlay(
          RoundedRectangle(cornerRadius: 14, style: .continuous)
            .strokeBorder(Color.accentColor.opacity(selected ? 1 : hover ? 0.46 : 0), lineWidth: 2))
        HStack(spacing: 6) {
          Image(systemName: selected ? "checkmark.circle.fill" : "circle")
            .foregroundStyle(selected ? Color.accentColor : Color.secondary)
          Text(theme.title).fontWeight(selected ? .semibold : .regular)
        }.font(.callout)
      }.contentShape(Rectangle())
    }
    .buttonStyle(.plain).onHover { hover = $0 }
    .animation(reduce ? nil : .easeOut(duration: 0.12), value: hover)
    .accessibilityLabel(theme.title).accessibilityAddTraits(selected ? .isSelected : [])
  }

  private func preview(dark: Bool) -> some View {
    let ink = dark ? Color.white : .black
    return ZStack {
      Color(white: dark ? 0.18 : 0.87)
      VStack(spacing: 0) {
        HStack(spacing: 3) {
          ForEach([Color.red, .orange, .green], id: \.self) { color in
            Circle().fill(color).frame(width: 4, height: 4)
          }
          Spacer()
        }.padding(.horizontal, 7).frame(height: 14)
        Rectangle().fill(ink.opacity(0.06)).frame(height: 0.5)
        HStack(spacing: 7) {
          RoundedRectangle(cornerRadius: 4).fill(ink.opacity(dark ? 0.18 : 0.08))
            .frame(width: 31).overlay {
              Image(systemName: "viewfinder").font(.system(size: 15, weight: .semibold))
                .foregroundStyle(dark ? Color.white : Color.black.opacity(0.65))
            }
          VStack(alignment: .leading, spacing: 5) {
            Capsule().fill(ink.opacity(0.55)).frame(width: 36, height: 4)
            Capsule().fill(ink.opacity(0.15)).frame(height: 3)
            Capsule().fill(ink.opacity(0.15)).frame(height: 3).padding(.trailing, 11)
          }
        }.padding(8)
      }
      .background(dark ? Color(white: 0.13) : Color.white, in: RoundedRectangle(cornerRadius: 7))
      .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(.white.opacity(0.14)))
      .shadow(color: .black.opacity(0.13), radius: 4, y: 2)
      .padding(.horizontal, 15).padding(.vertical, 12)
    }.accessibilityHidden(true)
  }
}
