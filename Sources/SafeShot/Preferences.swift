import Carbon.HIToolbox
import ServiceManagement
import SwiftUI

enum Action: Int, CaseIterable, Identifiable {
  case area, window, display, scroll
  case recordArea, recordWindow, recordScreen, pauseFilm, stopFilm
  static let shots: [Action] = [.area, .window, .display, .scroll]
  static let movies: [Action] = [.recordArea, .recordWindow, .recordScreen]
  static let controls: [Action] = [.pauseFilm, .stopFilm]
  var id: Int { rawValue }
  var title: String {
    ["区域截图", "窗口截图", "全屏截图", "滚动长截图", "区域录屏", "窗口录屏", "全屏录制", "暂停或继续录制", "停止录制"][id]
  }
  var symbol: String {
    [
      "viewfinder", "macwindow", "display", "arrow.up.and.down.square",
      "rectangle.dashed.badge.record", "macwindow", "record.circle", "pause.circle", "stop.circle",
    ][id]
  }
  var pref: String { "shortcut.\(id)" }
  var suggested: String { ["CS4", "CS5", "CS3", "CS6", "CS7", "CS8", "CS9", "COSP", "COSR"][id] }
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
  var flags: NSEvent.ModifierFlags {
    let mods = value.dropLast()
    var result = NSEvent.ModifierFlags()
    if mods.contains("C") { result.insert(.control) }
    if mods.contains("O") { result.insert(.option) }
    if mods.contains("D") { result.insert(.command) }
    if mods.contains("S") { result.insert(.shift) }
    return result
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
  var reserved: Bool {
    let prefix = value.dropLast()
    if prefix == "SD" || prefix == "CSD", let key = value.last, "3456".contains(key) { return true }
    return [
      "DQ", "DS", "DC", "DV", "DZ", "DX", "DA", "DW", "DO", "SDZ", "DH", "DM", "DP", "DN", "DT",
    ].contains(value)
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
  var recording = false
  func pause() {
    recording = true
    for ref in refs.values { UnregisterEventHotKey(ref) }
    refs.removeAll()
  }
  func resume() {
    guard recording else { return }
    recording = false
    for action in Action.allCases { _ = set(action, action.shortcut) }
  }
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
  private func register(_ action: Action, _ value: String) -> EventHotKeyRef? {
    let key = BindingKey(value: value)
    var ref: EventHotKeyRef?
    guard let code = key.code, handler != nil, !key.reserved,
      RegisterEventHotKey(
        UInt32(code), key.modifiers, EventHotKeyID(signature: 0x5353_4854, id: UInt32(action.id)),
        // Nonexclusive registration can notify two screenshot tools at once.
        GetApplicationEventTarget(), UInt32(kEventHotKeyExclusive), &ref) == noErr
    else { return nil }
    return ref
  }

  // Claim the complete set before touching saved shortcuts. A partial reset
  // can otherwise silently disable a working screenshot or recording control.
  static func reserveDefaults<Ref>(
    register: (Action, String) -> Ref?, release: (Ref) -> Void
  ) -> (refs: [Action: Ref], conflict: Action?) {
    var pending = [Action: Ref]()
    for action in Action.allCases {
      guard let ref = register(action, action.suggested) else {
        for ref in pending.values { release(ref) }
        return ([:], action)
      }
      pending[action] = ref
    }
    return (pending, nil)
  }

  func restoreDefaults() -> Action? {
    pause()
    let result = Self.reserveDefaults(register: register) { UnregisterEventHotKey($0) }
    if let conflict = result.conflict {
      resume()
      return conflict
    }
    refs = result.refs
    recording = false
    for action in Action.allCases { UserDefaults.standard.removeObject(forKey: action.pref) }
    failed.removeAll()
    objectWillChange.send()
    return nil
  }

  @discardableResult func set(_ action: Action, _ value: String) -> Bool {
    if value == action.shortcut, refs[action] != nil { return true }
    var ref: EventHotKeyRef?
    if !value.isEmpty {
      guard !Action.allCases.contains(where: { $0 != action && $0.shortcut == value }),
        let newRef = register(action, value)
      else {
        if refs[action] == nil { failed.insert(action) }
        return false
      }
      ref = newRef
    }
    if let old = refs[action] { UnregisterEventHotKey(old) }
    refs[action] = ref
    UserDefaults.standard.set(value, forKey: action.pref)
    failed.remove(action)
    objectWillChange.send()
    return true
  }
}

struct Preferences: View {
  @ObservedObject var keys: HotKeys
  let openImage: () -> Void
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
  @State var warningAction: Action?
  @State var tab = 0
  @Environment(\.accessibilityReduceMotion) var reduce
  @AppStorage("ink") var ink = 0
  @AppStorage("weight") var weight = 3
  @AppStorage("fontSize") var fontSize = 20
  @AppStorage("corner") var corner = 3
  @AppStorage("palette") var palette = 0
  @AppStorage("directory") var directory = ""
  @AppStorage("prefix") var prefix = "Safe Shot"
  @State var allowed = false
  @State var login = SMAppService.mainApp.status
  @State var loginError = ""
  let pages = ["通用", "截图", "标注", "安全打码", "快捷键", "快捷预览", "保存与导出", "关于", "录屏"]
  let symbols = [
    "gearshape", "viewfinder", "pencil.tip", "lock.shield", "command", "rectangle.on.rectangle",
    "square.and.arrow.down", "info.circle", "record.circle",
  ]
  var body: some View {
    NavigationSplitView {
      List(
        selection: Binding<Int?>(
          get: { tab },
          set: { value in
            if let value {
              stop()
              withAnimation(reduce ? nil : .easeOut(duration: 0.13)) { tab = value }
            }
          })
      ) {
        HStack(spacing: 9) {
          Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 38, height: 38)
          VStack(alignment: .leading, spacing: 2) {
            Text("Safe Shot").font(.system(size: 15, weight: .semibold))
            Text(
              Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
                ?? ""
            )
            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
          }
        }.padding(.vertical, 8).accessibilityElement(children: .combine).selectionDisabled()
        sidePage(0)
        Section("创作") {
          ForEach([1, 8, 2, 3], id: \.self) { sidePage($0) }
        }
        Section("工作流程") {
          ForEach([4, 5, 6], id: \.self) { sidePage($0) }
        }
        Section { sidePage(7) }
      }.listStyle(.sidebar).navigationSplitViewColumnWidth(min: 184, ideal: 202, max: 224)
    } detail: {
      Form {
        switch tab {
        case 0: generalPage
        case 1: capturePage
        case 2: annotationPage
        case 3: privacyPage
        case 4: shortcutPage
        case 5: previewPage
        case 6: exportPage
        case 8: recordingPage
        default: aboutPage
        }
      }.formStyle(.grouped).scrollContentBackground(.automatic)
        .id(tab).transition(.opacity)
        .navigationTitle(pages[tab])
    }
    .navigationSplitViewStyle(.balanced)
    .frame(minWidth: 762, idealWidth: 840, minHeight: 500, idealHeight: 650)
    .tint(irisInk)
    .onAppear { syncStatus() }
    #if DEBUG
      .onReceive(NotificationCenter.default.publisher(for: Notification.Name("ReviewTab"))) { n in
        if let page = n.object as? Int { tab = page }
      }
    #endif
    .onDisappear { stop() }
    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification))
    { _ in syncStatus() }
    .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in
      stop()
    }
  }
  func syncStatus() {
    allowed = CGPreflightScreenCaptureAccess()
    login = SMAppService.mainApp.status
  }
  func sidePage(_ index: Int) -> some View {
    Label(pages[index], systemImage: symbols[index]).tag(index).font(.body).padding(.vertical, 5)
  }
  @ViewBuilder var generalPage: some View {
    ThemePicker()
    Section("快速开始") {
      HStack(spacing: 10) {
        ForEach([Action.area, .recordArea]) { a in
          Button {
            launch(a)
          } label: {
            Label(a.title, systemImage: a == .area ? "viewfinder" : "record.circle")
              .frame(maxWidth: .infinity)
          }.help(keys.failed.contains(a) ? "快捷键冲突" : BindingKey(value: a.shortcut).name)
        }
        Button(action: openImage) {
          Label("打开图片", systemImage: "photo").frame(maxWidth: .infinity)
        }
      }.controlSize(.large)
      HStack {
        Label {
          Text(allowed ? "已允许截取屏幕" : "需要屏幕录制权限")
        } icon: {
          Image(systemName: allowed ? "checkmark.circle.fill" : "display")
            .foregroundStyle(allowed ? Color.green : Color.orange)
        }
        Spacer()
        if !allowed {
          Button("请求权限") {
            _ = CGRequestScreenCaptureAccess()
            syncStatus()
            if !allowed,
              let url = URL(
                string:
                  "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
            {
              NSWorkspace.shared.open(url)
            }
          }
        } else {
          Button("设置快捷键") { tab = 4 }.buttonStyle(.link)
        }
      }
      if !allowed {
        Text("授权后请重新打开 Safe Shot。编辑本地图片无需屏幕权限。")
          .foregroundStyle(.secondary).font(.callout)
      }
    }
    Section("启动") {
      Toggle(
        "登录时启动 Safe Shot",
        isOn: Binding(
          get: { login == .enabled || login == .requiresApproval },
          set: { value in
            Task { @MainActor in
              loginError = ""
              do {
                if value {
                  try SMAppService.mainApp.register()
                } else {
                  try await SMAppService.mainApp.unregister()
                }
              } catch { loginError = error.localizedDescription }
              syncStatus()
            }
          }))
      if login == .requiresApproval {
        Button("在登录项中允许…") { SMAppService.openSystemSettingsLoginItems() }
      }
      if !loginError.isEmpty { Text(loginError).foregroundStyle(.orange) }
    }
  }
  @ViewBuilder var capturePage: some View {
    Section("框选") {
      Toggle("显示像素放大镜", isOn: $loupe)
      Toggle("包含鼠标指针", isOn: $pointer)
      Toggle("双击选区直接复制", isOn: $quick)
    }
    Section("开始截图") {
      ForEach(Action.shots) { a in
        Button {
          launch(a)
        } label: {
          HStack {
            Label(a.title, systemImage: a.symbol)
            Spacer()
            KeyCap(text: keys.failed.contains(a) ? "快捷键冲突" : BindingKey(value: a.shortcut).name)
            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
          }.contentShape(Rectangle())
        }.buttonStyle(.plain)
      }
    }
  }
  @ViewBuilder var annotationPage: some View {
    Section("默认工具") {
      Toggle("记住上次使用的标注工具", isOn: $lastTool)
      Picker("颜色", selection: $ink) {
        ForEach(0..<7, id: \.self) { i in Text(["红", "橙", "绿", "蓝", "紫", "白", "黑"][i]).tag(i) }
      }
      Picker("线条粗细", selection: $weight) {
        ForEach([2, 3, 5, 8], id: \.self) { Text("\($0) pt").tag($0) }
      }.pickerStyle(.segmented).tint(iris)
      Stepper("字号  \(fontSize) pt", value: $fontSize, in: 10...120)
    }
    Section("编辑提示") {
      Text("按 V 选中标注，拖动控制点调整大小，按 Delete 删除。双击文字可修改内容。")
      Text("安全遮挡无法拖移或直接删除。如需重画，请使用 ⌘Z 撤销。").foregroundStyle(.secondary)
    }
  }
  @ViewBuilder var privacyPage: some View {
    Section("遮挡外观") {
      MaskSample(mode: mode, step: step, light: light, palette: palette)
      Picker("样式", selection: $mode) {
        ForEach(Mode.allCases, id: \.rawValue) { Text($0.label).tag($0.rawValue) }
      }.pickerStyle(.segmented).tint(iris).labelsHidden()
      Picker("配色", selection: $palette) {
        ForEach(Palette.allCases, id: \.rawValue) { Text($0.name).tag($0.rawValue) }
      }
      Toggle("浅色纹理", isOn: $light)
      Stepper("纹理尺寸   \(step) px", value: $step, in: 4...48, step: 2).disabled(
        mode == 2 || mode == 3)
    }
    Section {
      Stepper("保护边距   \(pad) pt", value: $pad, in: 0...32)
    } footer: {
      Text("纹理独立生成，不读取遮挡区域的颜色。缩小边距仅影响新遮挡。分享前请检查边缘、重复字段和上下文。")
    }
  }
  @ViewBuilder var previewPage: some View {
    Section {
      Toggle("复制或保存后显示快捷预览", isOn: $preview)
      Picker("屏幕位置", selection: $corner) {
        ForEach(0..<4, id: \.self) { i in Text(["左上角", "右上角", "左下角", "右下角"][i]).tag(i) }
      }.disabled(!preview)
      Stepper("停留时间   \(seconds) 秒", value: $seconds, in: 2...60).disabled(!preview)
    } footer: {
      Text("指针悬停时暂停计时。点击图片继续编辑，或把已处理的 PNG 拖入其他应用。")
    }
  }
  @ViewBuilder var exportPage: some View {
    Section("PNG 文件") {
      TextField("文件名前缀", text: $prefix)
      LabeledContent("示例", value: ExportSettings.filename()).foregroundStyle(.secondary).lineLimit(
        1)
      HStack {
        Text("起始目录")
        Spacer()
        Text(directory.isEmpty ? "上次使用的位置" : URL(fileURLWithPath: directory).lastPathComponent)
          .foregroundStyle(.secondary).lineLimit(1).help(directory)
        Button("选择…") {
          let panel = NSOpenPanel()
          panel.canChooseFiles = false
          panel.canChooseDirectories = true
          panel.canCreateDirectories = true
          if panel.runModal() == .OK, let url = panel.url { directory = url.path }
        }
        if !directory.isEmpty { Button("重置") { directory = "" } }
      }
    }
    Section("本机处理") {
      Label("只在你选择保存时写入图片", systemImage: "internaldrive")
      Text("复制、保存、拖放和贴图均使用合并后的图像，不携带原图图层或编辑记录。系统剪贴板可能同步到其他设备。").foregroundStyle(.secondary)
    }
  }
  var aboutPage: some View {
    Section {
      VStack(spacing: 12) {
        Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 100, height: 100)
        Text("Safe Shot").font(.title.bold())
        Text("Capture anything. Reveal only what you want.")
        Text(
          "版本 "
            + (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
              ?? "")
        ).font(.callout).foregroundStyle(.secondary)
      }.padding(24).frame(maxWidth: .infinity)
    }
  }
  @ViewBuilder var recordingPage: some View {
    RecordingPreferences(launch: launch)
  }
  @ViewBuilder var shortcutPage: some View {
    ForEach([Action.shots, Action.movies + Action.controls], id: \.self) { items in
      Section(items == Action.shots ? "截图" : "录屏") {
        ForEach(items) { a in
          HStack {
            VStack(alignment: .leading, spacing: 4) {
              Label(a.title, systemImage: a.symbol)
              if warningAction == a {
                Text(warning).font(.callout).foregroundStyle(.orange)
                  .fixedSize(horizontal: false, vertical: true)
              }
            }
            Spacer()
            if keys.failed.contains(a) {
              Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            }
            Button {
              record(a)
            } label: {
              KeyCap(text: listening == a ? "按下组合键…" : BindingKey(value: a.shortcut).name)
                .overlay(
                  RoundedRectangle(cornerRadius: 6).strokeBorder(
                    irisInk, lineWidth: listening == a ? 1.5 : 0))
            }.buttonStyle(.plain).accessibilityLabel("更改" + a.title + "快捷键")
            Button {
              stop()
              keys.set(a, "")
            } label: {
              Image(systemName: "xmark.circle")
            }.buttonStyle(.plain).help("停用")
          }
        }
      }
    }
    Section {
      HStack(spacing: 12) {
        if !warning.isEmpty && warningAction == nil {
          Text(warning).font(.callout).foregroundStyle(.orange)
            .fixedSize(horizontal: false, vertical: true)
        } else {
          Text("点击组合键后，按 ⌘、⌥ 或 ⌃ 加字母或数字。按 Esc 取消。")
            .font(.callout).foregroundStyle(.secondary)
        }
        Spacer(minLength: 0)
        Button("恢复默认快捷键") {
          stop()
          if let conflict = keys.restoreDefaults() {
            let key = BindingKey(value: conflict.suggested).name
            warning = "「\(conflict.title)」的 \(key) 不可用。已保留原设置。"
          }
        }.fixedSize()
      }
    }
  }
  func stop() {
    if let monitor = monitor { NSEvent.removeMonitor(monitor) }
    keys.resume()
    monitor = nil
    listening = nil
    warningAction = nil
    warning = ""
  }
  func record(_ a: Action) {
    stop()
    keys.pause()
    listening = a
    monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
      if e.keyCode == 53 {
        stop()
        return nil
      }
      guard let v = BindingKey.read(e) else {
        warningAction = a
        warning = "请加上 ⌘、⌥ 或 ⌃，再按字母或数字。"
        return nil
      }
      stop()
      if !keys.set(a, v) {
        warningAction = a
        if let other = Action.allCases.first(where: { $0 != a && $0.shortcut == v }) {
          warning = "已用于「\(other.title)」，请换一个组合键。"
        } else if BindingKey(value: v).reserved {
          warning = "这是系统或编辑器的保留快捷键。"
        } else {
          warning = "组合键不可用，已保留原快捷键。"
        }
      }
      return nil
    }
  }
}
struct MaskSample: View {
  let mode: Int, step: Int, light: Bool, palette: Int
  var body: some View {
    let mask = Mask(
      mode: Mode(rawValue: mode) ?? .pixel, step: step, pad: 0, light: light, seed: 381,
      palette: Palette(rawValue: palette) ?? .iris)
    if let r = try? Raster(760, 120),
      (try? r.cover(CGRect(x: 0, y: 0, width: 760, height: 120), mask)) != nil,
      let img = try? r.image()
    {
      Image(decorative: img, scale: 2).resizable().interpolation(.none).frame(height: 60).clipShape(
        RoundedRectangle(cornerRadius: 10))
    }
  }
}
