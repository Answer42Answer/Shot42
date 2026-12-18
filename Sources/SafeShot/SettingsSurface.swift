import SwiftUI

struct SettingsPane<Content: View>: View {
  @AppStorage(ShotMaterial.key) private var choice = ShotMaterial.glass
  @Environment(\.accessibilityReduceTransparency) private var reduce
  @ViewBuilder let content: () -> Content
  var body: some View {
    ScrollView {
      if #available(macOS 26, *), choice.resolved(reduce: reduce) == .glass {
        GlassEffectContainer(spacing: 8) { sections }
      } else {
        sections
      }
    }
  }
  private var sections: some View {
    VStack(alignment: .leading, spacing: 18, content: content)
      .padding(.horizontal, 24).padding(.vertical, 20)
  }
}

struct SettingsCard<Content: View>: View {
  private let title: String
  private let icon: String
  private let content: Content
  init(_ title: String, _ icon: String, @ViewBuilder content: () -> Content) {
    self.title = title
    self.icon = icon
    self.content = content()
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      if !title.isEmpty {
        HStack(spacing: 8) {
          Image(systemName: icon).foregroundStyle(.secondary)
          Text(title).accessibilityAddTraits(.isHeader)
        }.font(.system(size: 14, weight: .semibold))
      }
      content
    }
    .toggleStyle(.switch)
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.horizontal, 19).padding(.vertical, 17)
    .fixedSize(horizontal: false, vertical: true)
    .shotGlass(22)
  }
}

struct SettingRow<Content: View>: View {
  let title: String
  let content: Content
  init(_ title: String, @ViewBuilder content: () -> Content) {
    self.title = title
    self.content = content()
  }
  var body: some View {
    HStack(spacing: 12) {
      Text(title).fixedSize()
      Spacer(minLength: 0)
      content.labelsHidden()
    }.frame(minHeight: 23)
  }
}

struct SettingSwitch: View {
  let title: String
  @Binding var isOn: Bool
  init(_ title: String, isOn: Binding<Bool>) {
    self.title = title
    _isOn = isOn
  }
  var body: some View {
    SettingRow(title) { Toggle(title, isOn: $isOn) }
  }
}

struct SettingStepper: View {
  let title: String
  let unit: String
  @Binding var value: Int
  let range: ClosedRange<Int>
  var step: Int = 1
  var body: some View {
    SettingRow(title) {
      Text("\(value) \(unit)").monospacedDigit().foregroundStyle(.secondary)
      Stepper(title, value: $value, in: range, step: step).accessibilityValue("\(value) \(unit)")
    }
  }
}
