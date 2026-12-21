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
    [tr("区域截图", "Capture Area"), tr("窗口截图", "Capture Window"), tr("全屏截图", "Capture Display"), tr("滚动长截图", "Scroll Capture"), tr("区域录屏", "Record Area"), tr("窗口录屏", "Record Window"), tr("全屏录制", "Record Display"), tr("暂停或继续录制", "Pause or Resume"), tr("停止录制", "Stop Recording")][id]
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
      ? tr("未启用", "Disabled")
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
  @ObservedObject var updates: SoftwareUpdates
  let openImage: () -> Void
  let updateDock: (Bool) -> Bool
  var openPermissionGuide: () -> Void = {}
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
  @AppStorage("seconds") var seconds = 30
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
  @AppStorage("corner") var corner = 2
  @AppStorage("palette") var palette = Palette.surround.rawValue
  @AppStorage("directory") var directory = ""
  @AppStorage("prefix") var prefix = ShotBrand.name
  @State var allowed = false
  @State var login = SMAppService.mainApp.status
  @State var loginError = ""
  @AppStorage(Language.key) private var language = "zh-Hans"
  var pages: [String] { [tr("通用", "General"), tr("截图", "Screenshot"), tr("标注", "Annotations"), tr("安全打码", "Redaction"), tr("快捷键", "Shortcuts"), tr("快捷预览", "Quick Preview"), tr("保存与导出", "Save & Export"), tr("关于", "About"), tr("录屏", "Recording"), tr("水印", "Watermark")] }
  let symbols = [
    "gearshape", "viewfinder", "pencil.tip", "lock.shield", "command", "rectangle.on.rectangle",
    "square.and.arrow.down", "info.circle", "record.circle", "seal",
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
        Section(tr("创作", "Create")) {
          ForEach([1, 8, 2, 3, 9], id: \.self) { sidePage($0) }
        }
        Section(tr("工作流程", "Workflow")) {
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
        case 9: SettingsCard(tr("水印", "Watermark"), "seal") { WatermarkSettings() }
        default: aboutPage
        }
      }
      .id("\(tab)-\(language)").transition(.opacity)
      .navigationTitle(pages[tab])
      .toolbar {
        ToolbarItemGroup(placement: .primaryAction) {
          Button {
            launch(.area)
          } label: {
            Label(tr("截图", "Screenshot"), systemImage: "viewfinder")
          }
          .help(tr("截图", "Screenshot"))
          Button {
            launch(.recordArea)
          } label: {
            Label(tr("区域录屏", "Record Area"), systemImage: "record.circle")
          }
          .help(tr("区域录屏", "Record Area"))
          Button(action: openImage) { Label(tr("打开图片", "Open Image"), systemImage: "photo") }
            .help(tr("打开本地图片", "Open a local image"))
        }
      }
    }
    .navigationSplitViewStyle(.balanced)
    .frame(minWidth: 762, idealWidth: 840, minHeight: 500, idealHeight: 650)
    .environment(\.locale, Locale(identifier: language))
    .onChange(of: language) { _, _ in
      NotificationCenter.default.post(name: .shotLanguageChanged, object: nil)
    }
    .onAppear { syncStatus() }
    #if DEBUG
      .onReceive(NotificationCenter.default.publisher(for: Notification.Name("ReviewTab"))) { n in
        if let page = n.object as? Int { tab = page }
      }
    #endif
    .onDisappear { stop() }
    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification))
    { _ in syncStatus() }
    .onReceive(
      NotificationCenter.default.publisher(for: PermissionGuideController.permissionChangedNotification)
    ) { _ in syncStatus() }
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
    SettingsCard(tr("语言", "Language"), "globe") { LanguagePicker() }
    ThemePicker()
    SettingsCard(tr("屏幕录制权限", "Screen Recording Access"), "display") {
      HStack {
        Label {
          Text(allowed ? tr("已允许截取屏幕", "Screen capture allowed") : tr("需要屏幕录制权限", "Screen recording access required"))
        } icon: {
          Image(systemName: allowed ? "checkmark.circle.fill" : "display")
            .foregroundStyle(allowed ? Color.green : Color.orange)
        }
        Spacer()
        if !allowed {
          Button(tr("拖拽授权引导", "Guided Setup")) {
            _ = CGRequestScreenCaptureAccess()
            syncStatus()
            if !allowed {
              openPermissionGuide()
            }
          }
          .mainAction()
        } else {
          Button(tr("设置快捷键", "Set Shortcuts")) { tab = 4 }.buttonStyle(.link)
        }
      }
      if !allowed {
        Text(tr("将悬浮引导中的 Shot42 图标直接拖入系统设置列表即可完成授权，无需点「+」查找应用。编辑本地图片无需屏幕权限。", "Drag the Shot42 icon from the floating guide into System Settings—no need to browse with +. Local image editing works without screen access."))
          .foregroundStyle(.secondary).font(.callout)
      }
    }
    SettingsCard(tr("常用选项", "General Options"), "slider.horizontal.3") {
      SettingSwitch(tr("截图时悬停高亮窗口", "Highlight windows on hover"), isOn: $snapWindows)
      SettingSwitch(
        tr("在 Dock 中显示 Shot42", "Show Shot42 in the Dock"),
        isOn: Binding(
          get: { showDock },
          set: { enabled in
            dockError = !updateDock(enabled)
            if !dockError { showDock = enabled }
          }))
      if dockError {
        Text(tr("无法更改 Dock 图标，已保留原设置。", "Could not change the Dock icon. Previous setting kept.")).foregroundStyle(.secondary)
      } else if !showDock {
        Text(tr("仍可从菜单栏打开。若图标被隐藏，再次打开 Shot42 即可回到当前任务或设置。", "You can still open Shot42 from the menu bar. If the icon is hidden, reopen Shot42 to return to your task or settings."))
          .font(.callout).foregroundStyle(.secondary)
      }
      SettingSwitch(
        tr("登录时启动 Shot42", "Open Shot42 at login"),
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
        Button(tr("在登录项中允许…", "Allow in Login Items…")) { SMAppService.openSystemSettingsLoginItems() }
      }
      if !loginError.isEmpty { Text(loginError).foregroundStyle(.orange) }
    }
  }
  @ViewBuilder var capturePage: some View {
    SettingsCard(tr("选取方式", "Selection"), "viewfinder") {
      SettingSwitch(tr("悬停高亮窗口", "Highlight windows on hover"), isOn: $snapWindows)
      Text(snapWindows ? tr("单击截取高亮窗口，拖动框选区域。按 Tab 切换重叠窗口。", "Click to capture a highlighted window or drag to select an area. Press Tab to switch overlapping windows.") : tr("拖动框选区域。也可以用「窗口截图」单独选择窗口。", "Drag to select an area or use Capture Window to choose a window."))
        .font(.callout).foregroundStyle(.secondary)
      Divider()
      SettingSwitch(tr("显示像素放大镜", "Show pixel magnifier"), isOn: $loupe)
      SettingSwitch(tr("包含鼠标指针", "Include pointer"), isOn: $pointer)
      SettingSwitch(tr("确认截图时自动复制", "Copy on confirmation"), isOn: $autoCopy)
      Text(
        autoCopy
          ? (floatCapture
            ? tr("调整选区时不复制。完成、保存或贴图时，复制最终画面。", "Adjusting a selection leaves the clipboard alone. Done, Save and Pin copy the finished image.")
            : tr("已跳过选区确认，截图将直接复制。", "Confirmation is off. Captures are copied immediately."))
          : tr("仅在点「完成」或按 ⌘C 时复制。保存、贴图和拼接长图不会自动复制。", "Only Done or ⌘C copies the image. Save, Pin and Scroll Capture leave the clipboard alone.")
      )
      .font(.callout).foregroundStyle(.secondary)
    }
    SettingsCard(tr("开始截图", "Start Capture"), "camera") {
      ForEach(Action.shots) { a in
        Button {
          launch(a)
        } label: {
          HStack {
            Label(a.title, systemImage: a.symbol)
            Spacer()
            KeyCap(text: keys.failed.contains(a) ? tr("快捷键冲突", "Shortcut conflict") : BindingKey(value: a.shortcut).name)
            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
          }.contentShape(Rectangle())
        }.buttonStyle(.plain)
      }
    }
  }
  @ViewBuilder var annotationPage: some View {
    SettingsCard(tr("默认工具", "Default Tools"), "pencil.tip") {
      SettingSwitch(tr("打开大图编辑时记住上次工具", "Remember the last tool in the editor"), isOn: $lastTool)
      SettingRow(tr("颜色", "Color")) {
        Picker(tr("颜色", "Color"), selection: $ink) {
          ForEach(0..<7, id: \.self) { i in Text([tr("红", "Red"), tr("橙", "Orange"), tr("绿", "Green"), tr("蓝", "Blue"), tr("紫", "Purple"), tr("白", "White"), tr("黑", "Black")][i]).tag(i) }
        }
      }
      SettingRow(tr("线条粗细", "Stroke width")) {
        Picker(tr("线条粗细", "Stroke width"), selection: $weight) {
          ForEach([2, 3, 5, 8], id: \.self) { Text("\($0) pt").tag($0) }
        }.pickerStyle(.segmented)
      }
      SettingStepper(title: tr("字号", "Font size"), unit: "pt", value: $fontSize, range: 10...120)
    }
    SettingsCard(tr("编辑提示", "Editing Tips"), "keyboard") {
      Text(tr("直接拖动标注，拖动控制点调整大小，双击文字修改内容。按 Delete 删除，按住 ⌥ 可在标注上新绘制。", "Drag an annotation to move it or its handles to resize. Double-click text to edit. Press Delete to remove it or hold ⌥ to draw over it."))
      Text(tr("安全遮挡无法拖移或直接删除。如需重画，请使用 ⌘Z 撤销。", "Redactions are locked. Undo with ⌘Z to redraw one.")).foregroundStyle(.secondary)
    }
  }
  @ViewBuilder var privacyPage: some View {
    SettingsCard(tr("遮挡外观", "Redaction Appearance"), "square.grid.3x3.fill") {
      MaskSample(mode: mode, step: step, light: light, palette: palette)
      SettingRow(tr("样式", "Style")) {
        Picker(tr("样式", "Style"), selection: $mode) {
          ForEach(Mode.allCases, id: \.rawValue) { Text($0.label).tag($0.rawValue) }
        }.pickerStyle(.segmented)
      }
      SettingRow(tr("配色", "Palette")) {
        Picker(tr("配色", "Palette"), selection: $palette) {
          ForEach(Palette.allCases, id: \.rawValue) { Text($0.name).tag($0.rawValue) }
        }
      }
      SettingSwitch(tr("浅色纹理", "Light textures"), isOn: $light)
      SettingStepper(title: tr("纹理尺寸", "Texture size"), unit: "px", value: $step, range: 4...48, step: 2)
        .disabled(mode == 2 || mode == 3)
    }
    SettingsCard(tr("隐私保护", "Privacy"), "lock.shield") {
      SettingStepper(title: tr("保护边距", "Safety margin"), unit: "pt", value: $pad, range: 0...32)
      Text(tr("「跟随周围」只参考截图范围内所有遮挡框以外的颜色。色块独立生成，缩小边距只影响新遮挡。", "Match Surroundings samples only outside all masks in the crop. Tiles are generated independently. Smaller margins apply only to new masks."))
        .font(.callout).foregroundStyle(.secondary)
    }
  }
  @ViewBuilder var previewPage: some View {
    SettingsCard(tr("确认截图", "Confirm Capture"), "rectangle.on.rectangle") {
      SettingSwitch(
        tr("保留选区以便调整", "Keep selection adjustable"), isOn: Binding(get: { floatCapture || !autoCopy }, set: { floatCapture = $0 })
      ).disabled(!autoCopy)
      Text(
        floatCapture || !autoCopy
          ? tr("松开鼠标后，选区外保持暗色。拖动选区调整位置，拖动边角调整大小。点「完成」或按回车复制。", "The background stays dimmed. Drag the selection to move or resize it. Click Done or press Return to copy.")
          : tr("松开鼠标后直接复制到剪贴板。", "Copy to the clipboard on release.") + (preview ? tr("点击快捷预览可编辑图片。", "Click Quick Preview to edit.") : "")
      ).font(.callout).foregroundStyle(.secondary)
    }
    SettingsCard(tr("快捷预览", "Quick Preview"), "rectangle.inset.bottomright.filled") {
      SettingSwitch(
        floatCapture || !autoCopy ? tr("完成或保存后显示快捷预览", "Show preview after confirming or saving") : tr("复制或保存后显示快捷预览", "Show preview after copying or saving"), isOn: $preview)
      SettingRow(tr("屏幕位置", "Position")) {
        Picker(tr("屏幕位置", "Position"), selection: $corner) {
          ForEach(0..<4, id: \.self) { i in Text([tr("左上角", "Top left"), tr("右上角", "Top right"), tr("左下角", "Bottom left"), tr("右下角", "Bottom right")][i]).tag(i) }
        }.pickerStyle(.segmented).disabled(!preview)
      }
      SettingStepper(title: tr("停留时间", "Duration"), unit: tr("秒", "s"), value: $seconds, range: 5...120, step: 5).disabled(!preview)
      Divider()
      Text(tr("多张截图自动堆叠展示，悬停显示操作按钮并暂停计时，支持直接拖入其他应用或向下拖至边缘临时隐藏。", "Multiple captures stack cleanly. Hover a card for actions and to pause the timer, drag directly into apps, or tuck to the edge to hide temporarily."))
        .font(.callout).foregroundStyle(.secondary)
    }
  }
  @ViewBuilder var exportPage: some View {
    SettingsCard(tr("PNG 文件", "PNG Files"), "photo") {
      SettingRow(tr("文件名前缀", "Filename prefix")) {
        TextField(tr("文件名前缀", "Filename prefix"), text: $prefix).textFieldStyle(.roundedBorder).frame(maxWidth: 260)
      }
      LabeledContent(tr("示例", "Example"), value: ExportSettings.filename()).foregroundStyle(.secondary).lineLimit(
        1)
      HStack {
        Text(tr("起始目录", "Default folder"))
        Spacer()
        Text(directory.isEmpty ? tr("上次使用的位置", "Last location") : URL(fileURLWithPath: directory).lastPathComponent)
          .foregroundStyle(.secondary).lineLimit(1).help(directory)
        Button(tr("选择…", "Choose…")) {
          let panel = NSOpenPanel()
          panel.canChooseFiles = false
          panel.canChooseDirectories = true
          panel.canCreateDirectories = true
          if panel.runModal() == .OK, let url = panel.url { directory = url.path }
        }
        if !directory.isEmpty { Button(tr("重置", "Reset")) { directory = "" } }
      }
    }
    SettingsCard(tr("本机处理", "On-device Processing"), "lock.shield") {
      Label(tr("只在你选择保存时写入图片", "Images are saved only when you choose Save"), systemImage: "internaldrive")
      Text(tr("复制、保存、拖放和贴图均使用合并后的图像，不携带原图图层或编辑记录。系统剪贴板可能同步到其他设备。", "Copy, Save, drag and pin use flattened images without original layers or edit history. The system clipboard can sync across devices.")).foregroundStyle(.secondary)
    }
  }
  var aboutPage: some View {
    SettingsCard("", "") {
      VStack(spacing: 12) {
        Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 100, height: 100)
        Text(ShotBrand.name).font(.title.bold())
        Text(tr("随心截取，只分享你想分享的。", "Capture freely. Share only what you choose."))
        if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString")
          as? String,
          let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        {
          Text(tr("版本 \(version)（\(build)）", "Version \(version) (\(build))")).font(.callout).foregroundStyle(.secondary)
        }
        Button(action: updates.check) {
          Label(updates.title, systemImage: "arrow.triangle.2.circlepath")
        }
        .buttonStyle(.borderedProminent).controlSize(.large)
        .disabled(!updates.canCheck)
        Toggle(tr("每天自动检查更新", "Automatically check for updates daily"),
               isOn: Binding(get: { updates.checksAutomatically }, set: updates.enableAutomaticChecks))
          .toggleStyle(.switch).controlSize(.small)
        Text(tr("由你确认后再下载和重启安装。", "You decide when to download and restart to install."))
          .font(.caption).foregroundStyle(.secondary)
        Divider().frame(maxWidth: 420).padding(.vertical, 6)
        VStack(spacing: 8) {
          Label(
            tr("开源项目 · Answer42Answer/Shot42", "Open Source · Answer42Answer/Shot42"),
            systemImage: "chevron.left.forwardslash.chevron.right"
          )
          .font(.callout.weight(.semibold))
          Text(
            tr(
              "Shot42 已在 GitHub 开源。如果觉得顺手，欢迎去点一颗 ⭐️ Star 支持，也欢迎提 Issue 或建议一起打磨体验！",
              "Shot42 is open source on GitHub. If you enjoy using it, please give us a ⭐️ Star and share issues or ideas!"
            )
          )
          .font(.caption)
          .foregroundStyle(.secondary)
          .multilineTextAlignment(.center)
          .frame(maxWidth: 420)
          HStack(spacing: 10) {
            Button {
              NSWorkspace.shared.open(ShotBrand.githubURL)
            } label: {
              Label(tr("GitHub 仓库主页", "Star on GitHub"), systemImage: "star.fill")
            }
            .buttonStyle(.bordered)
            Button {
              NSWorkspace.shared.open(ShotBrand.releasesURL)
            } label: {
              Label(tr("下载最新版本", "Latest Releases"), systemImage: "arrow.down.circle")
            }
            .buttonStyle(.bordered)
          }
        }
        .padding(.vertical, 4)
        Text(tr("Answer42 · 答案42", "Answer42")).font(.caption.weight(.medium)).foregroundStyle(.secondary)
      }.padding(24).frame(maxWidth: .infinity)
    }
  }
  @ViewBuilder var recordingPage: some View {
    RecordingPreferences(launch: launch)
  }
  @ViewBuilder var shortcutPage: some View {
    ForEach([Action.shots, Action.movies + Action.controls], id: \.self) { items in
      SettingsCard(
        items == Action.shots ? tr("截图", "Screenshot") : tr("录屏", "Recording"), items == Action.shots ? "viewfinder" : "record.circle"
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
              KeyCap(text: listening == a ? tr("按下组合键…", "Press a shortcut…") : BindingKey(value: a.shortcut).name)
                .overlay(
                  RoundedRectangle(cornerRadius: 6).strokeBorder(
                    irisInk, lineWidth: listening == a ? 1.5 : 0))
            }.buttonStyle(.plain).accessibilityLabel(tr("更改\(a.title)快捷键", "Change \(a.title) shortcut"))
            Button {
              stop()
              keys.set(a, "")
            } label: {
              Image(systemName: "xmark.circle")
            }.buttonStyle(.plain).help(tr("停用", "Disable"))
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
          Text(tr("点击组合键后，按 ⌘、⌥ 或 ⌃ 加字母或数字。按 Esc 取消。", "Click a shortcut, then press ⌘, ⌥ or ⌃ with a letter or number. Press Esc to cancel."))
            .font(.callout).foregroundStyle(.secondary)
        }
        Spacer(minLength: 0)
        Button(tr("恢复默认快捷键", "Restore Default Shortcuts")) {
          stop()
          if let conflict = keys.restoreDefaults() {
            let key = BindingKey(value: conflict.suggested).name
            warning = tr("「\(conflict.title)」的 \(key) 不可用。已保留原设置。", "\(key) is unavailable for \(conflict.title). Previous settings kept.")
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
        warning = tr("请加上 ⌘、⌥ 或 ⌃，再按字母或数字。", "Press ⌘, ⌥ or ⌃ with a letter or number.")
        return nil
      }
      stop()
      if !keys.set(a, v) {
        warningAction = a
        if let other = Action.allCases.first(where: { $0 != a && $0.shortcut == v }) {
          warning = tr("已用于「\(other.title)」，请换一个组合键。", "Already assigned to \(other.title). Choose a different shortcut.")
        } else if BindingKey(value: v).reserved {
          warning = tr("这是系统或编辑器的保留快捷键。", "Reserved by macOS or the editor.")
        } else {
          warning = tr("组合键不可用，已保留原快捷键。", "Shortcut unavailable. Previous shortcut kept.")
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
      Text(tr("效果预览", "Preview")).font(.caption).foregroundStyle(.secondary)
    }
    .padding(14).background(Color(nsColor: background), in: RoundedRectangle(cornerRadius: 12))
    .accessibilityElement(children: .ignore).accessibilityLabel(tr("邮箱打码示例", "Email redaction example"))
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
