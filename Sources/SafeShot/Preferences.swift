import Carbon.HIToolbox
import SwiftUI

enum Action: Int, CaseIterable, Identifiable {
  case area, window, display, scroll
  var id: Int { rawValue }
  var title: String { ["区域截图", "窗口截图", "全屏截图", "滚动长截图"][id] }
  var symbol: String { ["viewfinder", "macwindow", "display", "arrow.up.and.down.square"][id] }
  var pref: String { "shortcut.\(id)" }
  var suggested: String { ["CS4", "CS5", "CS3", "CS6"][id] }
  var shortcut: String { UserDefaults.standard.string(forKey: pref) ?? suggested }
}
struct BindingKey {
  static let codes = Array("ASDFHGZXCV§BQWERYT123465=97-80]OU[IP")
  static let extra: [Character: Int] = ["L": 37, "J": 38, "K": 40, "N": 45, "M": 46]
  let value: String
  var name: String {
    value.isEmpty
      ? "未启用"
      : String(value.dropLast()).replacingOccurrences(of: "C", with: "⌃").replacingOccurrences(
        of: "O", with: "⌥"
      ).replacingOccurrences(of: "S", with: "⇧").replacingOccurrences(of: "D", with: "⌘")
        + String(value.suffix(1))
  }
  var code: Int? {
    guard let k = value.last else { return nil }
    return Self.extra[k] ?? Self.codes.firstIndex(of: k)
  }
  var modifiers: UInt32 {
    var result: UInt32 = 0
    let mods = value.dropLast()
    if mods.contains("C") { result |= UInt32(controlKey) }
    if mods.contains("S") { result |= UInt32(shiftKey) }
    if mods.contains("O") { result |= UInt32(optionKey) }
    if mods.contains("D") { result |= UInt32(cmdKey) }
    return result
  }
  static func read(_ event: NSEvent) -> String? {
    let flags = event.modifierFlags
    var mods = ""
    if flags.contains(.control) { mods += "C" }
    if flags.contains(.option) { mods += "O" }
    if flags.contains(.shift) { mods += "S" }
    if flags.contains(.command) { mods += "D" }
    let n = Int(event.keyCode)
    guard !mods.isEmpty, mods != "S",
      let key = extra.first(where: { $0.value == n })?.key ?? (n < codes.count ? codes[n] : nil),
      key.isLetter || key.isNumber
    else { return nil }
    return mods + String(key)
  }
}
final class HotKeys: ObservableObject {
  private var refs: [Action: EventHotKeyRef] = [:]
  private var handler: EventHandlerRef?
  @Published var failed = Set<Action>()
  var invoke: ((Action) -> Void)?
  func start() {
    var spec = EventTypeSpec(
      eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
    InstallEventHandler(
      GetApplicationEventTarget(),
      { _, event, opaque in
        guard let opaque = opaque, let event = event else { return OSStatus(eventNotHandledErr) }
        var key = EventHotKeyID(signature: 0, id: 0)
        let status = GetEventParameter(
          event, EventParamName(kEventParamDirectObject),
          EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &key)
        if status == noErr, key.signature == 0x5353_4854, let action = Action(rawValue: Int(key.id))
        {
          Unmanaged<HotKeys>.fromOpaque(opaque).takeUnretainedValue().invoke?(action)
          return noErr
        }
        return OSStatus(eventNotHandledErr)
      }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), &handler)
    for action in Action.allCases { _ = set(action, action.shortcut) }
  }
  @discardableResult func set(_ action: Action, _ value: String) -> Bool {
    if value == action.shortcut, refs[action] != nil { return true }
    var ref: EventHotKeyRef?
    if !value.isEmpty {
      let key = BindingKey(value: value)
      guard let code = key.code, handler != nil,
        !Action.allCases.contains(where: { $0 != action && $0.shortcut == value }),
        RegisterEventHotKey(
          UInt32(code), key.modifiers, EventHotKeyID(signature: 0x5353_4854, id: UInt32(action.id)),
          GetApplicationEventTarget(), 0, &ref) == noErr
      else {
        if refs[action] == nil { failed.insert(action) }
        return false
      }
    }
    if let old = refs[action] { UnregisterEventHotKey(old) }
    refs[action] = ref
    UserDefaults.standard.set(value, forKey: action.pref)
    failed.remove(action)
    objectWillChange.send()
    return true
  }
}

extension View {
  @ViewBuilder func shotGlass(_ radius: CGFloat = 22, solid: Bool = false) -> some View {
    let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
    if solid {
      background(Color(nsColor: .windowBackgroundColor), in: shape).overlay(
        shape.stroke(.primary.opacity(0.2)))
    } else {
      #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
          glassEffect(.regular, in: shape)
        } else {
          background(.regularMaterial, in: shape).overlay(shape.stroke(.white.opacity(0.3)))
        }
      #else
        background(.regularMaterial, in: shape).overlay(shape.stroke(.white.opacity(0.3)))
      #endif
    }
  }
}
let iris = Color(red: 0.42, green: 0.30, blue: 0.93)

struct Preferences: View {
  @ObservedObject var keys: HotKeys
  let launch: (Action) -> Void
  @AppStorage("preview") var preview = true
  @AppStorage("quick") var quick = false
  @AppStorage("pointer") var pointer = false
  @AppStorage("loupe") var loupe = true
  @AppStorage("light") var light = false
  @AppStorage("pad") var pad = 4
  @AppStorage("step") var step = 12
  @AppStorage("mode") var mode = 0
  @AppStorage("seconds") var seconds = 6
  @AppStorage("lastTool") var lastTool = false
  @State var listening: Action?
  @State var monitor: Any?
  @State var warning = ""
  @State var tab = 0
  @Environment(\.accessibilityReduceMotion) var reduce
  let pages = ["截图", "安全打码", "快捷键"]
  let symbols = ["viewfinder", "lock.shield", "command"]
  var body: some View {
    HStack(spacing: 0) {
      VStack(alignment: .leading, spacing: 5) {
        HStack {
          Image(systemName: "viewfinder").font(.title).foregroundStyle(iris)
          Text("Safe Shot").font(.system(size: 16, weight: .bold, design: .rounded))
        }.padding(.bottom, 22).padding(.leading, 8)
        ForEach(pages.indices, id: \.self) { i in
          Button {
            stop()
            withAnimation(reduce ? nil : .easeOut(duration: 0.18)) { tab = i }
          } label: {
            HStack {
              Image(systemName: symbols[i]).frame(width: 20).foregroundStyle(iris)
              Text(pages[i]).fontWeight(tab == i ? .semibold : .regular)
              Spacer()
            }.padding(9).background(
              iris.opacity(tab == i ? 0.13 : 0), in: RoundedRectangle(cornerRadius: 10)
            )
            .contentShape(Rectangle())
          }.buttonStyle(.plain)
        }
        Spacer()
        Text("Safe Shot    0.1").font(.caption).foregroundStyle(.secondary).padding(10)
      }.padding(14).frame(width: 166).background(.thinMaterial)
      Divider()
      VStack(alignment: .leading, spacing: 0) {
        Text(pages[tab]).font(.title2.bold()).padding(.horizontal, 22).padding(.top, 16)
        Form {
          if tab == 0 {
            Section("捕捉") {
              Toggle("显示像素放大镜", isOn: $loupe)
              Toggle("包含鼠标指针", isOn: $pointer)
              Toggle("记住上次使用的标注工具", isOn: $lastTool)
            }
            Section("完成截图后") {
              Toggle("显示快捷预览", isOn: $preview)
              if preview { Stepper("停留 \(seconds) 秒", value: $seconds, in: 2...30) }
              Toggle("双击选区直接复制", isOn: $quick)
            }
            Button("开始区域截图") { launch(.area) }.buttonStyle(.borderedProminent)
          } else if tab == 1 {
            Section("默认外观") {
              MaskSample(mode: mode, step: step, light: light)
              Picker("样式", selection: $mode) {
                ForEach(Mode.allCases, id: \.rawValue) { Text($0.label).tag($0.rawValue) }
              }.pickerStyle(.segmented).labelsHidden()
              Stepper("纹理尺寸   \(step) px", value: $step, in: 4...32, step: 2).disabled(
                mode == 2 || mode == 3)
              Toggle("浅色纹理", isOn: $light)
            }
            Section {
              Stepper("额外保护边距   \(pad) pt", value: $pad, in: 0...20)
            } footer: {
              Text("遮挡纹理独立生成。分享前请检查边缘、重复信息和上下文，必要时扩大范围。")
            }
          } else {
            Section {
              ForEach(Action.allCases) { a in
                HStack {
                  Text(a.title)
                  Spacer()
                  if keys.failed.contains(a) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                  }
                  Button(listening == a ? "按下组合键…" : BindingKey(value: a.shortcut).name) {
                    record(a)
                  }.frame(width: 115)
                  Button {
                    stop()
                    keys.set(a, "")
                  } label: {
                    Image(systemName: "xmark.circle")
                  }.buttonStyle(.plain).help("停用")
                }
              }
            } footer: {
              Text("点击快捷键后，按下含 ⌘、⌥ 或 ⌃ 的字母或数字组合。Esc 取消。")
            }
            if !warning.isEmpty { Text(warning).foregroundStyle(.orange) }
            Button("恢复默认快捷键") {
              stop()
              for a in Action.allCases { keys.set(a, "") }
              for a in Action.allCases { keys.set(a, a.suggested) }
            }
          }
        }.formStyle(.grouped).id(tab).transition(.opacity)
      }
    }.frame(width: 640, height: 450).tint(iris).onDisappear { stop() }
      .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) {
        _ in stop()
      }
  }
  func stop() {
    if let monitor = monitor { NSEvent.removeMonitor(monitor) }
    monitor = nil
    listening = nil
    warning = ""
  }
  func record(_ a: Action) {
    stop()
    listening = a
    monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
      if e.keyCode == 53 {
        stop()
        return nil
      }
      guard let v = BindingKey.read(e) else {
        warning = "请加入修饰键并使用字母或数字。"
        return nil
      }
      stop()
      if !keys.set(a, v) { warning = "组合键不可用，已保留原快捷键。" }
      return nil
    }
  }
}
struct MaskSample: View {
  let mode: Int, step: Int, light: Bool
  var body: some View {
    let mask = Mask(
      mode: Mode(rawValue: mode) ?? .pixel, step: step, pad: 0, light: light, seed: 381)
    if let r = try? Raster(760, 120),
      (try? r.cover(CGRect(x: 0, y: 0, width: 760, height: 120), mask)) != nil,
      let img = try? r.image()
    {
      Image(decorative: img, scale: 2).resizable().interpolation(.none).frame(height: 60).clipShape(
        RoundedRectangle(cornerRadius: 10))
    }
  }
}
