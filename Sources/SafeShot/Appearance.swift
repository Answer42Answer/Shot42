import SwiftUI

// AppKit is the source of truth for both native windows and SwiftUI hosts.
// "light" is the existing screenshot texture preference and must stay separate.
enum ShotTheme: String, CaseIterable, Identifiable {
  case system, light, dark
  static let key = "interfaceTheme"
  var id: String { rawValue }
  var title: String {
    switch self {
    case .system: "跟随系统"
    case .light: "浅色"
    case .dark: "深色"
    }
  }
  var symbol: String {
    switch self {
    case .system: "circle.lefthalf.filled"
    case .light: "sun.max"
    case .dark: "moon"
    }
  }
  static func current(in defaults: UserDefaults = .standard) -> Self {
    Self(rawValue: defaults.string(forKey: key) ?? "") ?? .system
  }
  @MainActor func apply() {
    switch self {
    case .system: NSApp.appearance = nil
    case .light: NSApp.appearance = NSAppearance(named: .aqua)
    case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
    }
  }
  @MainActor func select() {
    UserDefaults.standard.set(rawValue, forKey: Self.key)
    apply()
  }
}

enum ShotMaterial: String, CaseIterable, Identifiable {
  case glass, frost, solid
  static let key = "controlMaterial"
  var id: String { rawValue }
  var title: String {
    switch self {
    case .glass: "液态玻璃"
    case .frost: "磨砂玻璃"
    case .solid: "不透明"
    }
  }
  static var supportsGlass: Bool {
    if #available(macOS 26, *) { return true }
    return false
  }
  func resolved(reduce: Bool, supported: Bool = supportsGlass) -> Self {
    if reduce { return .solid }
    return self == .glass && !supported ? .frost : self
  }
}

let brandNS = NSColor(name: "Iris") { appearance in
  appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    ? NSColor(srgbRed: 0.75, green: 0.68, blue: 1, alpha: 1)
    : NSColor(srgbRed: 0.34, green: 0.21, blue: 0.79, alpha: 1)
}
let iris = Color(red: 0.39, green: 0.265, blue: 0.88)
let irisInk = Color(nsColor: brandNS)
let stageNS = NSColor(name: "Studio") { appearance in
  appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    ? NSColor(srgbRed: 0.105, green: 0.106, blue: 0.122, alpha: 1)
    : NSColor(srgbRed: 0.932, green: 0.936, blue: 0.955, alpha: 1)
}

private struct ControlSurface: ViewModifier {
  @AppStorage(ShotMaterial.key) private var choice = ShotMaterial.glass
  @Environment(\.accessibilityReduceTransparency) private var reduce
  @Environment(\.colorSchemeContrast) private var contrast
  let radius: CGFloat
  let solid: Bool
  @ViewBuilder func body(content: Content) -> some View {
    let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
    let mode = choice.resolved(reduce: solid || reduce)
    let line = contrast == .increased ? 0.45 : 0.14
    if #available(macOS 26, *), mode == .glass {
      content.glassEffect(.regular, in: shape)
    } else if mode == .solid {
      content.background(Color(nsColor: .windowBackgroundColor), in: shape)
        .overlay(shape.strokeBorder(.primary.opacity(line), lineWidth: 1).allowsHitTesting(false))
    } else {
      content.background(.regularMaterial, in: shape)
        .overlay(
          shape.strokeBorder(.primary.opacity(line), lineWidth: 0.75).allowsHitTesting(false))
    }
  }
}

// Edge-to-edge window chrome is the base layer. In Liquid Glass mode keep
// this neutral so toolbar groups above it never have to sample other glass.
private struct PanelSurface: ViewModifier {
  @AppStorage(ShotMaterial.key) private var choice = ShotMaterial.glass
  @Environment(\.accessibilityReduceTransparency) private var reduce
  func body(content: Content) -> some View {
    content.background {
      if choice.resolved(reduce: reduce) == .frost {
        Rectangle().fill(.regularMaterial)
      } else {
        Color(nsColor: .windowBackgroundColor)
      }
    }
  }
}

private struct ActionSurface: ViewModifier {
  @AppStorage(ShotMaterial.key) private var choice = ShotMaterial.glass
  @Environment(\.accessibilityReduceTransparency) private var reduce
  let tint: Color
  @ViewBuilder func body(content: Content) -> some View {
    if #available(macOS 26, *), choice.resolved(reduce: reduce) == .glass {
      content.buttonStyle(.glassProminent).tint(tint)
    } else {
      content.buttonStyle(.borderedProminent).tint(tint)
    }
  }
}

extension View {
  func shotGlass(_ radius: CGFloat = 22, solid: Bool = false) -> some View {
    modifier(ControlSurface(radius: radius, solid: solid))
  }
  func panelSurface() -> some View {
    modifier(PanelSurface())
  }
  func mainAction(_ tint: Color = iris) -> some View {
    modifier(ActionSurface(tint: tint))
  }
}

// A neutral mat around media, never part of the encoded content.
struct StudioMat: View {
  @Environment(\.colorSchemeContrast) private var contrast
  var body: some View {
    Color(nsColor: stageNS).overlay {
      if contrast == .standard {
        Canvas { context, size in
          var grid = Path()
          for x in stride(from: 10.0, to: size.width, by: 18) {
            for y in stride(from: 10.0, to: size.height, by: 18) {
              grid.addEllipse(in: CGRect(x: x, y: y, width: 1.25, height: 1.25))
            }
          }
          context.fill(grid, with: .color(.primary.opacity(0.115)))
        }
      }
    }.allowsHitTesting(false).accessibilityHidden(true)
  }
}

struct KeyCap: View {
  let text: String
  var body: some View {
    Text(text).font(.system(size: 12, weight: .medium, design: .rounded)).monospacedDigit()
      .foregroundStyle(.primary).padding(.horizontal, 8).frame(minHeight: 23)
      .background(.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 6))
      .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.primary.opacity(0.10)))
  }
}
