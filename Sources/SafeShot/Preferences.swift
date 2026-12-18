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
  let scrollKeys = ScrollKeys()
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
        guard status == noErr else { return OSStatus(eventNotHandledErr) }
        let keys = Unmanaged<HotKeys>.fromOpaque(opaque).takeUnretainedValue()
        if keys.scrollKeys.handle(key) { return noErr }
        if key.signature == 0x5353_4854, let action = Action(rawValue: Int(key.id)) {
          keys.invoke?(action)
          return noErr
        }
        return OSStatus(eventNotHandledErr)
      }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), &handler)
    if handler != nil { scrollKeys.register = ScrollKeys.reserve }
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
  let updateDock: (Bool) -> Bool
  let launch: (Action) -> Void
  @AppStorage(DockIcon.key) private var showDock = true
  @State private var dockError = false
  @AppStorage("preview") var preview = true
  @AppStorage("floatCapture") var floatCapture = true
  @AppStorage("autoCopy") var autoCopy = true
  @AppStorage("pointer") var pointer = false
  @AppStorage("loupe") var loupe = true
  @AppStorage("snapWindows") var snapWindows = true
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
  @AppStorage("palette") var palette = Palette.surround.rawValue
  @AppStorage("directory") var directory = ""
  @AppStorage("prefix") var prefix = ShotBrand.name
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
            Text(ShotBrand.name).font(.system(size: 15, weight: .semibold))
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
      SettingsPane {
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
      }
      .id(tab).transition(.opacity)
      .navigationTitle(pages[tab])
      .toolbar {
        ToolbarItemGroup(placement: .primaryAction) {
          Button {
            launch(.area)
          } label: {
            Label("截图", systemImage: "viewfinder")
          }
          .help("截图")
          Button {
            launch(.recordArea)
          } label: {
            Label("区域录屏", systemImage: "record.circle")
          }
          .help("区域录屏")
          Button(action: openImage) { Label("打开图片", systemImage: "photo") }
            .help("打开本地图片")
        }
      }
    }
    .navigationSplitViewStyle(.balanced)
    .frame(minWidth: 762, idealWidth: 840, minHeight: 500, idealHeight: 650)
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
    SettingsCard("屏幕录制权限", "display") {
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
        Text("授权后请重新打开 Shot42。编辑本地图片无需屏幕权限。")
          .foregroundStyle(.secondary).font(.callout)
      }
    }
    SettingsCard("常用选项", "slider.horizontal.3") {
      SettingSwitch("截图时悬停高亮窗口", isOn: $snapWindows)
      SettingSwitch(
        "在 Dock 中显示 Shot42",
        isOn: Binding(
          get: { showDock },
          set: { enabled in
            dockError = !updateDock(enabled)
            if !dockError { showDock = enabled }
          }))
      if dockError {
        Text("无法更改 Dock 图标，已保留原设置。").foregroundStyle(.secondary)
      } else if !showDock {
        Text("仍可从菜单栏打开。若图标被隐藏，再次打开 Shot42 即可回到当前任务或设置。")
          .font(.callout).foregroundStyle(.secondary)
      }
      SettingSwitch(
        "登录时启动 Shot42",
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
    SettingsCard("选取方式", "viewfinder") {
      SettingSwitch("悬停高亮窗口", isOn: $snapWindows)
      Text(snapWindows ? "单击截取高亮窗口，拖动框选区域。按 Tab 切换重叠窗口。" : "拖动框选区域。也可以用「窗口截图」单独选择窗口。")
        .font(.callout).foregroundStyle(.secondary)
      Divider()
      SettingSwitch("显示像素放大镜", isOn: $loupe)
      SettingSwitch("包含鼠标指针", isOn: $pointer)
      SettingSwitch("确认截图时自动复制", isOn: $autoCopy)
      Text(
        autoCopy
          ? (floatCapture
            ? "调整选区时不复制。完成、保存或贴图时，复制最终画面。"
            : "已跳过选区确认，截图将直接复制。")
          : "仅在点「完成」或按 ⌘C 时复制。保存、贴图和拼接长图不会自动复制。"
      )
      .font(.callout).foregroundStyle(.secondary)
    }
    SettingsCard("开始截图", "camera") {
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
    SettingsCard("默认工具", "pencil.tip") {
      SettingSwitch("打开大图编辑时记住上次工具", isOn: $lastTool)
      SettingRow("颜色") {
        Picker("颜色", selection: $ink) {
          ForEach(0..<7, id: \.self) { i in Text(["红", "橙", "绿", "蓝", "紫", "白", "黑"][i]).tag(i) }
        }
      }
      SettingRow("线条粗细") {
        Picker("线条粗细", selection: $weight) {
          ForEach([2, 3, 5, 8], id: \.self) { Text("\($0) pt").tag($0) }
        }.pickerStyle(.segmented)
      }
      SettingStepper(title: "字号", unit: "pt", value: $fontSize, range: 10...120)
    }
    SettingsCard("编辑提示", "keyboard") {
      Text("直接拖动标注，拖动控制点调整大小，双击文字修改内容。按 Delete 删除，按住 ⌥ 可在标注上新绘制。")
      Text("安全遮挡无法拖移或直接删除。如需重画，请使用 ⌘Z 撤销。").foregroundStyle(.secondary)
    }
  }
  @ViewBuilder var privacyPage: some View {
    SettingsCard("遮挡外观", "square.grid.3x3.fill") {
      MaskSample(mode: mode, step: step, light: light, palette: palette)
      SettingRow("样式") {
        Picker("样式", selection: $mode) {
          ForEach(Mode.allCases, id: \.rawValue) { Text($0.label).tag($0.rawValue) }
        }.pickerStyle(.segmented)
      }
      SettingRow("配色") {
        Picker("配色", selection: $palette) {
          ForEach(Palette.allCases, id: \.rawValue) { Text($0.name).tag($0.rawValue) }
        }
      }
      SettingSwitch("浅色纹理", isOn: $light)
      SettingStepper(title: "纹理尺寸", unit: "px", value: $step, range: 4...48, step: 2)
        .disabled(mode == 2 || mode == 3)
    }
    SettingsCard("隐私保护", "lock.shield") {
      SettingStepper(title: "保护边距", unit: "pt", value: $pad, range: 0...32)
      Text("「跟随周围」只参考截图范围内所有遮挡框以外的颜色。色块独立生成，缩小边距只影响新遮挡。")
        .font(.callout).foregroundStyle(.secondary)
    }
  }
  @ViewBuilder var previewPage: some View {
    SettingsCard("确认截图", "rectangle.on.rectangle") {
      SettingSwitch(
        "保留选区以便调整", isOn: Binding(get: { floatCapture || !autoCopy }, set: { floatCapture = $0 })
      ).disabled(!autoCopy)
      Text(
        floatCapture || !autoCopy
          ? "松开鼠标后，选区外保持暗色。拖动选区调整位置，拖动边角调整大小。点「完成」或按回车复制。"
          : "松开鼠标后直接复制到剪贴板。" + (preview ? "点击快捷预览可编辑图片。" : "")
      ).font(.callout).foregroundStyle(.secondary)
    }
    SettingsCard("快捷预览", "rectangle.inset.bottomright.filled") {
      SettingSwitch(
        floatCapture || !autoCopy ? "完成或保存后显示快捷预览" : "复制或保存后显示快捷预览", isOn: $preview)
      SettingRow("屏幕位置") {
        Picker("屏幕位置", selection: $corner) {
          ForEach(0..<4, id: \.self) { i in Text(["左上角", "右上角", "左下角", "右下角"][i]).tag(i) }
        }.pickerStyle(.segmented).disabled(!preview)
      }
      SettingStepper(title: "停留时间", unit: "秒", value: $seconds, range: 2...60).disabled(!preview)
      Divider()
      Text("指针悬停时暂停计时。点击图片继续编辑，或把已处理的 PNG 拖入其他应用。")
        .font(.callout).foregroundStyle(.secondary)
    }
  }
  @ViewBuilder var exportPage: some View {
    SettingsCard("PNG 文件", "photo") {
      SettingRow("文件名前缀") {
        TextField("文件名前缀", text: $prefix).textFieldStyle(.roundedBorder).frame(maxWidth: 260)
      }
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
    SettingsCard("本机处理", "lock.shield") {
      Label("只在你选择保存时写入图片", systemImage: "internaldrive")
      Text("复制、保存、拖放和贴图均使用合并后的图像，不携带原图图层或编辑记录。系统剪贴板可能同步到其他设备。").foregroundStyle(.secondary)
    }
  }
  var aboutPage: some View {
    SettingsCard("", "") {
      VStack(spacing: 12) {
        Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 100, height: 100)
        Text(ShotBrand.name).font(.title.bold())
        Text("随心截取，只分享你想分享的。")
        if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString")
          as? String,
          let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        {
          Text("版本 \(version)（\(build)）").font(.callout).foregroundStyle(.secondary)
        }
        Text("Answer42 · 答案42").font(.caption.weight(.medium)).foregroundStyle(.secondary)
      }.padding(24).frame(maxWidth: .infinity)
    }
  }
  @ViewBuilder var recordingPage: some View {
    RecordingPreferences(launch: launch)
  }
  @ViewBuilder var shortcutPage: some View {
    ForEach([Action.shots, Action.movies + Action.controls], id: \.self) { items in
      SettingsCard(
        items == Action.shots ? "截图" : "录屏", items == Action.shots ? "viewfinder" : "record.circle"
      ) {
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
    SettingsCard("", "") {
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
  @Environment(\.colorScheme) private var scheme
  var body: some View {
    let background = scheme == .dark ? NSColor(white: 0.18, alpha: 1) : .white
    HStack(spacing: 0) {
      Image(systemName: "envelope").foregroundStyle(.secondary).padding(.trailing, 10)
      if let image = try? preview(on: background) {
        Image(decorative: image, scale: 2).interpolation(.none)
      } else {
        Image(systemName: "lock.fill")
      }
      Text("@example.com").font(.system(size: 14, weight: .medium))
      Spacer()
      Text("效果预览").font(.caption).foregroundStyle(.secondary)
    }
    .padding(14).background(Color(nsColor: background), in: RoundedRectangle(cornerRadius: 12))
    .accessibilityElement(children: .ignore).accessibilityLabel("邮箱打码示例")
  }
  private func preview(on color: NSColor) throws -> CGImage {
    let source = try Raster(288, 76)
    source.context.setFillColor(color.cgColor)
    let crop = CGRect(x: 0, y: 0, width: 288, height: 76)
    source.context.fill(crop)
    let mask = Mask(
      mode: Mode(rawValue: mode) ?? .pixel, step: step, pad: 0, light: light,
      seed: 381, palette: Palette(rawValue: palette) ?? .surround)
    let mark = Mark(
      tool: .mask, points: [CGPoint(x: 6, y: 6), CGPoint(x: 282, y: 70)],
      width: 1, color: .black, mask: mask)
    return try Raster.render(source.image(), crop: crop, scale: 1, marks: [mark])
  }
}
