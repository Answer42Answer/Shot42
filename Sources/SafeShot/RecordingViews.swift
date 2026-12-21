import AVFoundation
import SwiftUI

enum ShieldTool: String, CaseIterable, Identifiable {
  case watch, fixed, follow
  var label: String {
    switch self {
    case .watch: tr("预览", "Preview")
    case .fixed: tr("固定打码", "Fixed mask")
    case .follow: tr("追踪打码", "Track mask")
    }
  }
  var id: String { rawValue }
  var icon: String {
    switch self {
    case .watch: return "play.rectangle"
    case .fixed: return "lock.fill"
    case .follow: return "scope"
    }
  }
}
func timeLabel(_ time: Double, decimal: Bool = false) -> String {
  let n = Int(max(0, time.isFinite ? time : 0) * 10)
  let result =
    n >= 36000
    ? String(format: "%d:%02d:%02d", n / 36000, (n / 600) % 60, n / 10 % 60)
    : String(format: "%02d:%02d", n / 600, n / 10 % 60)
  return decimal ? result + "." + String(n % 10) : result
}

struct MaskDrawing: View {
  let tool: ShieldTool
  var masks: [FilmMask] = []
  var drawingChanged: (Bool) -> Void = { _ in }
  let add: (FilmMask) -> Void
  @State private var draft: CGRect?
  var body: some View {
    GeometryReader { g in
      let w = g.size.width
      let h = g.size.height
      ZStack(alignment: .topLeading) {
        Color.clear
        ForEach(masks) { m in
          let r = m.rect.applying(.init(scaleX: w, y: h))
          Rectangle().fill(Color.gray)
            .overlay {
              if let tile = FilmMask.tile {
                Image(decorative: tile, scale: 2).resizable(resizingMode: .tile)
              }
            }.clipped()
            .overlay(
              Rectangle().strokeBorder(
                m.follows ? .mint : Color.white.opacity(0.48),
                style: StrokeStyle(lineWidth: 1, dash: m.follows ? [5, 2] : []))
            )
            .overlay {
              if r.height > 22 && r.width > 22 {
                Image(systemName: m.follows ? "scope" : "lock.fill").font(.caption).foregroundStyle(
                  .white)
              }
            }
            .frame(width: r.width, height: r.height).offset(x: r.minX, y: r.minY)
        }
        if let r = draft {
          Rectangle().fill(Color.gray).overlay(
            Rectangle().strokeBorder(.white, style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
          )
          .frame(width: r.width, height: r.height).offset(x: r.minX, y: r.minY)
        }
      }.contentShape(Rectangle())
        .gesture(
          DragGesture(minimumDistance: 2).onChanged { e in
            if draft == nil { drawingChanged(true) }
            draft = box(e, w, h)
          }.onEnded { e in
            draft = nil
            drawingChanged(false)
            let r = box(e, w, h)
            guard r.width >= 5, r.height >= 5 else {
              NSSound.beep()
              return
            }
            let norm = r.applying(.init(scaleX: 1 / w, y: 1 / h)).intersection(FilmMask.unit)
            add(FilmMask(rect: norm, follows: tool == .follow))
          }
        )
        .onHover { inside in if inside { NSCursor.crosshair.set() } else { NSCursor.arrow.set() } }
        .allowsHitTesting(tool != .watch)
    }
  }
  private func box(_ e: DragGesture.Value, _ w: CGFloat, _ h: CGFloat) -> CGRect {
    CGRect(
      origin: e.startLocation,
      size: CGSize(
        width: e.location.x - e.startLocation.x, height: e.location.y - e.startLocation.y)
    ).standardized.intersection(CGRect(x: 0, y: 0, width: w, height: h))
  }
}

struct AudioLevelBars: View {
  let level: Double
  var activeColor: Color = Color(.sRGB, red: 0.24, green: 0.80, blue: 0.44)

  var body: some View {
    HStack(spacing: 1.5) {
      ForEach(0..<4, id: \.self) { index in
        let threshold = Double(index) * 0.24
        let filled = max(0.18, min(1.0, (level - threshold) / 0.26))
        RoundedRectangle(cornerRadius: 1)
          .fill(level > threshold ? (index == 3 && level > 0.88 ? Color.orange : activeColor) : Color.primary.opacity(0.18))
          .frame(width: 2.5, height: 4 + CGFloat(index) * 2.2 * CGFloat(filled) + 2)
      }
    }
    .frame(height: 13, alignment: .bottom)
    .animation(.easeOut(duration: 0.08), value: level)
  }
}

struct RecordingPreferences: View {
  let launch: (Action) -> Void
  @State var micStatus = AVCaptureDevice.authorizationStatus(for: .audio)
  @AppStorage("filmMic") var microphone = false
  @AppStorage("filmSound") var system = false
  @AppStorage("filmNoCursor") var noCursor = false
  @AppStorage("filmDelay") var delay = 3
  @AppStorage("filmRate") var fps = 30
  @AppStorage("filmFormat") var format = RecordFormat.mp4.rawValue
  @AppStorage("filmGIFPreset") var gifPreset = GIFPreset.standard.rawValue
  @AppStorage("filmAfterCapture") var afterCapture = "quick"
  var body: some View {
    SettingsCard(tr("录制范围", "Capture area"), "record.circle") {
      ForEach(Action.movies) { a in
        Button {
          launch(a)
        } label: {
          HStack {
            Label(a.title, systemImage: a.symbol)
            Spacer()
            KeyCap(text: BindingKey(value: a.shortcut).name)
            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
          }.contentShape(Rectangle())
        }.buttonStyle(.plain)
      }
    }
    SettingsCard(tr("录制默认值", "Recording Defaults"), "slider.horizontal.3") {
      HStack {
        Text(tr("麦克风", "Microphone"))
        Spacer()
        if micStatus == .notDetermined {
          Button(tr("允许麦克风…", "Allow microphone…")) {
            Task {
              _ = await AVCaptureDevice.requestAccess(for: .audio)
              micStatus = AVCaptureDevice.authorizationStatus(for: .audio)
            }
          }
        } else if micStatus == .authorized {
          Label(tr("已授权", "Allowed"), systemImage: "checkmark.circle.fill").font(.caption).foregroundStyle(
            .secondary)
        } else {
          Button(tr("打开系统设置", "Open System Settings")) {
            NSWorkspace.shared.open(
              URL(
                string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone"
              )!)
          }
        }
        Toggle(tr("麦克风", "Microphone"), isOn: $microphone).labelsHidden()
      }.onReceive(
        NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
      ) { _ in micStatus = AVCaptureDevice.authorizationStatus(for: .audio) }
      SettingSwitch(tr("系统声音", "System audio"), isOn: $system)
      SettingSwitch(tr("显示指针", "Show pointer"), isOn: Binding(get: { !noCursor }, set: { noCursor = !$0 }))
      SettingRow(tr("倒计时", "Countdown")) {
        Picker(tr("倒计时", "Countdown"), selection: $delay) { delayChoices }.pickerStyle(.segmented)
      }
      SettingRow(tr("帧率上限", "Frame rate limit")) {
        Picker(tr("帧率上限", "Frame rate limit"), selection: $fps) {
          Text("30 fps").tag(30)
          Text("60 fps").tag(60)
        }.pickerStyle(.segmented)
      }
      SettingRow(tr("默认格式", "Default format")) {
        Picker(tr("默认格式", "Default format"), selection: $format) {
          Text("MP4").tag(RecordFormat.mp4.rawValue)
          Text("GIF").tag(RecordFormat.gif.rawValue)
        }.pickerStyle(.segmented)
      }
      SettingRow(tr("GIF 画质", "GIF quality")) {
        Picker(tr("GIF 画质", "GIF quality"), selection: $gifPreset) {
          ForEach(GIFPreset.allCases) { preset in
            Text(preset.title).tag(preset.rawValue)
          }
        }.pickerStyle(.menu).frame(maxWidth: 168)
      }
      SettingRow(tr("录制完成后", "After recording")) {
        Picker(tr("录制完成后", "After recording"), selection: $afterCapture) {
          Text(tr("悬浮预览卡", "Quick Access")).tag("quick")
          Text(tr("打开剪辑器", "Video Editor")).tag("editor")
        }.pickerStyle(.segmented)
      }
    }
    SettingsCard(tr("本机隐私", "Privacy"), "lock.shield") {
      Text(tr("在录屏工具栏选固定或追踪打码，直接在目标画面上框选。目标暂时消失时画面会定格，找回后继续。", "Choose a fixed or tracking mask on the toolbar, then drag over the target. The image freezes while a missing target is being located."))
      Text(tr("剪辑使用本机临时文件，关闭编辑器后清理。只有导出的视频会保留。", "Editing uses temporary local files. Closing the editor removes them. Only exported videos remain.")).foregroundStyle(.secondary)
    }
  }
}
@ViewBuilder private var delayChoices: some View {
  ForEach([0, 3, 5, 10], id: \.self) { n in Text(n == 0 ? tr("关闭", "Off") : tr("\(n) 秒", "\(n) s")).tag(n) }
}

struct ShieldPicker: View {
  @Binding var selection: ShieldTool
  var includePlayback = false
  @Environment(\.accessibilityReduceMotion) private var reduce
  @Namespace private var highlight
  var body: some View {
    HStack(spacing: 2) {
      ForEach(includePlayback ? ShieldTool.allCases : [.fixed, .follow]) { tool in
        Button {
          withAnimation(reduce ? nil : .snappy(duration: 0.19)) { selection = tool }
        } label: {
          HStack(spacing: 6) {
            Image(systemName: tool.icon).font(.system(size: 13, weight: .medium))
            Text(tool.label).font(.system(size: 12, weight: .medium))
          }
          .frame(width: tool == .watch ? 71 : 94, height: 30)
          .foregroundStyle(tool == selection ? Color.white : Color.primary)
          .background {
            if selection == tool {
              Capsule().fill(iris).matchedGeometryEffect(id: "tool", in: highlight)
            }
          }
          .contentShape(Capsule())
        }
        .buttonStyle(PressFeedback()).accessibilityLabel(tool.label)
        .accessibilityAddTraits(tool == selection ? .isSelected : [])
      }
    }.padding(4).shotGlass(19)
  }
}

struct ShieldCount: View {
  let count: Int
  var body: some View {
    Label(tr("已遮挡 \(count) 处", "\(count) masked"), systemImage: "lock.shield.fill").labelStyle(.titleAndIcon)
      .font(.callout.weight(.medium)).monospacedDigit().foregroundStyle(irisInk)
      .padding(.horizontal, 10).frame(height: 25)
      .background(irisInk.opacity(0.095), in: Capsule())
  }
}

enum RecordingLayout {
  static func overlay(selected: CGRect, screen: CGRect) -> CGRect {
    guard !screen.contains(selected) else { return selected }
    // A window may straddle screens. Keep its complete image, never a clipped ROI.
    let scale = min(1, screen.width / selected.width, screen.height / selected.height)
    let w = selected.width * scale
    let h = selected.height * scale
    return CGRect(
      x: max(screen.minX, min(selected.midX - w / 2, screen.maxX - w)),
      y: max(screen.minY, min(selected.midY - h / 2, screen.maxY - h)), width: w, height: h)
  }

  static func toolbar(target: CGRect, visible: CGRect, flipped: Bool = false) -> CGRect {
    let width = min(820, visible.width - 16)
    let height: CGFloat = width < 800 ? 178 : 128
    let x = max(visible.minX + 8, min(target.midX - width / 2, visible.maxX - width - 8))
    var y = visible.minY + 12
    if target.minY - visible.minY >= height + 12 {
      y = target.minY - height - 6
    } else if visible.maxY - target.maxY >= height + 12 {
      y = target.maxY + 6
    }
    if flipped {
      y = y + height / 2 < visible.midY ? visible.maxY - height - 8 : visible.minY + 8
    }
    return CGRect(x: x.rounded(), y: y.rounded(), width: width, height: height)
  }
}

struct RecordingMaskPlane: View {
  @ObservedObject var model: MovieController
  let poster: CGImage
  var body: some View {
    Image(decorative: poster, scale: 1).resizable()
      .overlay {
        MaskDrawing(
          tool: model.tool, masks: model.options.masks,
          drawingChanged: { model.drawingMask = $0 }
        ) { mark in
          guard model.phase == .setup, mark.valid else { return }
          model.options.masks.append(mark)
        }
      }
  }
}

// A click on the floating toolbar should perform its action even when a
// different panel became key after a drag.
final class RecordingHost<Content: View>: NSHostingView<Content> {
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

// Keep the primary action's actual enabled state and its visible tint together.
// An inactive borderless panel must not turn an enabled Record control gray.
struct StartRecordingButton: NSViewRepresentable {
  let waiting: Bool
  let action: () -> Void

  final class Control: NSButton {
    var begin: (() -> Void)?
    override var intrinsicContentSize: NSSize { NSSize(width: 104, height: 35) }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    @objc func activateRecording() { if isEnabled { begin?() } }

    override func draw(_ dirtyRect: NSRect) {
      let active = NSColor(srgbRed: isHighlighted ? 0.69 : 0.84, green: 0.11, blue: 0.18, alpha: 1)
      (isEnabled ? active : NSColor.labelColor.withAlphaComponent(0.1)).setFill()
      NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2)
        .fill()
      let ink: NSColor = isEnabled ? .white : .secondaryLabelColor
      let text = NSAttributedString(
        string: title,
        attributes: [
          .font: NSFont.systemFont(ofSize: 13, weight: .semibold), .foregroundColor: ink,
        ])
      let size = text.size()
      let x = floor(bounds.midX - (size.width + 21) / 2)
      let mark = NSRect(x: x, y: bounds.midY - 7, width: 14, height: 14)
      ink.set()
      let ring = NSBezierPath(ovalIn: mark.insetBy(dx: 0.8, dy: 0.8))
      ring.lineWidth = 1.6
      ring.stroke()
      NSBezierPath(ovalIn: mark.insetBy(dx: 4, dy: 4)).fill()
      text.draw(at: NSPoint(x: x + 21, y: floor(bounds.midY - size.height / 2)))
    }
  }
  func makeNSView(context: Context) -> Control {
    let button = Control()
    button.isBordered = false
    button.setButtonType(.momentaryChange)
    button.target = button
    button.action = #selector(Control.activateRecording)
    return button
  }
  func updateNSView(_ button: Control, context: Context) {
    button.begin = action
    button.isEnabled = context.environment.isEnabled
    button.title = waiting ? tr("准备中…", "Preparing…") : tr("开始录制", "Record")
    button.toolTip = button.isEnabled ? tr("开始录制  ↩", "Record  ↩") : tr("请先完成当前操作", "Finish the current task first")
    button.setAccessibilityLabel(button.title)
    button.needsDisplay = true
  }
}

struct RecordingSetup: View {
  @ObservedObject var model: MovieController
  @ObservedObject private var micMeter: AudioInputMonitor
  let name: String
  let compact: Bool
  @State private var showCustomSize = false
  @State private var customW = "1920"
  @State private var customH = "1080"

  init(model: MovieController, name: String, compact: Bool) {
    self.model = model
    self._micMeter = ObservedObject(wrappedValue: model.micMonitor)
    self.name = name
    self.compact = compact
  }

  private var hint: String {
    if !model.message.isEmpty { return model.message }
    if model.phase == .authorizing { return tr("正在确认录制权限…", "Checking recording permissions…") }
    if model.loadingMask { return tr("正在获取当前画面…", "Getting current frame…") }
    if model.drawingMask { return tr("松开鼠标完成打码", "Release to apply mask") }
    if model.needsMask {
      return model.tool == .follow
        ? tr("请框选要追踪的内容，或按 Esc 返回", "Drag over the tracking target or press Esc to return") : tr("请框选固定打码范围，或按 Esc 返回", "Drag to set a fixed mask or press Esc to return")
    }
    if model.tool != .watch { return tr("可继续框选，按 Esc 返回实况，按回车开始录制", "Add another mask, Esc for live view, Return to record") }
    if !model.options.masks.isEmpty { return tr("已锁定录制范围，按 ⌘Z 逐次撤销打码后可调整", "Area locked. Press ⌘Z to undo masks before adjusting.") }
    if model.options.system { return tr("系统声音会包含其他应用和通知的声音。", "System audio includes other apps and notifications.") }
    if model.canAdjust { return tr("拖动框内移动，拖动边角缩放，回车开始录制", "Drag to move or resize. Press Return to record.") }
    return ""
  }
  var body: some View {
    VStack(spacing: 5) {
      Spacer(minLength: 0)
      if !hint.isEmpty {
        Text(hint).font(.callout.weight(.medium)).lineLimit(2)
          .foregroundStyle(model.message.isEmpty ? Color.primary : Color.orange)
          .padding(.horizontal, 14).padding(.vertical, 7).shotGlass(17)
      }
      let layout =
        compact ? AnyLayout(VStackLayout(spacing: 6)) : AnyLayout(HStackLayout(spacing: 12))
      layout {
        HStack(spacing: 5) {
          PanelGrip().frame(width: 19, height: 30)
          Menu {
            ForEach(Action.movies) { a in
              Button {
                model.reselect(a)
              } label: {
                Label(a.title, systemImage: a.symbol)
              }
            }
            if model.canAdjust {
              Divider()
              ForEach(RecordingAspectPreset.allCases) { preset in
                Button {
                  model.applyAspectPreset(preset)
                } label: {
                  if model.aspectPreset == preset {
                    Label(preset.title, systemImage: "checkmark")
                  } else {
                    Text(preset.title)
                  }
                }
              }
              Divider()
              Button(tr("自定义尺寸…", "Custom Size…")) {
                if let t = model.target {
                  customW = "\(t.width)"
                  customH = "\(t.height)"
                }
                showCustomSize = true
              }
            }
          } label: {
            Text(name).lineLimit(1).truncationMode(.middle).frame(maxWidth: 96)
          }.menuStyle(.borderlessButton).fixedSize()
            .disabled(!model.options.masks.isEmpty || model.loadingMask)
            .help(model.options.masks.isEmpty ? tr("重新选择范围或画幅比例", "Reselect area or aspect ratio") : tr("撤销打码后可重新选择范围", "Undo masks to change the area"))
            .popover(isPresented: $showCustomSize) {
              VStack(alignment: .leading, spacing: 10) {
                Text(tr("录制尺寸（像素）", "Recording Size (px)")).font(.headline)
                HStack(spacing: 8) {
                  TextField(tr("宽", "Width"), text: $customW).frame(width: 68).textFieldStyle(.roundedBorder)
                  Text("×").foregroundStyle(.secondary)
                  TextField(tr("高", "Height"), text: $customH).frame(width: 68).textFieldStyle(.roundedBorder)
                }
                HStack {
                  Spacer()
                  Button(tr("取消", "Cancel")) { showCustomSize = false }
                  Button(tr("应用", "Apply")) {
                    if let w = Int(customW.trimmingCharacters(in: .whitespaces)),
                      let h = Int(customH.trimmingCharacters(in: .whitespaces)),
                      w >= 64, h >= 64
                    {
                      model.applyCustomDimensions(pixelWidth: w, pixelHeight: h)
                      showCustomSize = false
                    } else {
                      NSSound.beep()
                    }
                  }.keyboardShortcut(.defaultAction)
                }
              }.padding(14).frame(width: 210)
            }
          Divider().frame(height: 19)
          HStack(spacing: 3) {
            toggle($model.options.mic, icon: "mic", name: tr("麦克风", "Microphone"))
            if model.options.mic {
              AudioLevelBars(level: micMeter.level)
                .padding(.trailing, 2)
              if model.availableMics.count > 1 {
                Menu {
                  Button {
                    model.options.micDeviceID = nil
                  } label: {
                    if model.options.micDeviceID == nil {
                      Label(tr("系统默认麦克风", "System Default"), systemImage: "checkmark")
                    } else {
                      Text(tr("系统默认麦克风", "System Default"))
                    }
                  }
                  Divider()
                  ForEach(model.availableMics) { dev in
                    Button {
                      model.options.micDeviceID = dev.id
                    } label: {
                      if model.options.micDeviceID == dev.id {
                        Label(dev.name, systemImage: "checkmark")
                      } else {
                        Text(dev.name)
                      }
                    }
                  }
                } label: {
                  Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
                }.menuStyle(.borderlessButton).fixedSize()
                  .help(tr("选择麦克风输入设备", "Choose microphone input"))
              }
            }
          }
          toggle($model.options.system, icon: "speaker.wave.2", name: tr("系统声音", "System audio"))
          KeyButton(
            icon: model.options.camera ? "video.fill" : "video.slash",
            title: tr("摄像头出镜", "Webcam bubble")
              + (model.options.camera ? tr("已开，点击关闭", " on, click to turn off") : tr("已关，点击打开", " off, click to turn on")),
            selected: model.options.camera
          ) {
            model.options.camera.toggle()
          }
          Button {
            model.options.format = model.options.format == .mp4 ? .gif : .mp4
          } label: {
            Text(model.options.format.label)
              .font(.system(size: 11, weight: .bold, design: .rounded))
              .foregroundStyle(model.options.format == .gif ? Color.white : Color.primary)
              .padding(.horizontal, 7)
              .frame(height: 24)
              .background(
                Capsule().fill(model.options.format == .gif ? iris : Color.primary.opacity(0.09)))
          }
          .buttonStyle(PressFeedback())
          .help(tr("切换输出格式（MP4 视频 / GIF 动图）", "Toggle format (MP4 / GIF)"))
          Menu {
            Picker(tr("倒计时", "Countdown"), selection: $model.options.countdown) { delayChoices }
              .pickerStyle(.inline)
            Divider()
            Picker(tr("帧率", "Frame rate"), selection: $model.options.fps) {
              Text("30 fps").tag(30)
              Text("60 fps").tag(60)
            }.pickerStyle(.inline)
            if model.options.format == .gif {
              Divider()
              Picker(tr("GIF 画质", "GIF quality"), selection: $model.options.gifPreset) {
                ForEach(GIFPreset.allCases) { preset in
                  Text(preset.title).tag(preset)
                }
              }.pickerStyle(.inline)
            }
            Toggle(tr("显示指针", "Show pointer"), isOn: $model.options.cursor)
            Toggle(tr("按键提示 (⌘)", "Show keystrokes"), isOn: $model.options.captureKeys)
            if model.options.captureKeys && !KeystrokeFormatter.hasAccessibilityPermission {
              Button(tr("前往授权辅助功能…", "Grant Accessibility Access…")) {
                KeystrokeFormatter.openAccessibilitySettings()
              }
            }
            if model.availableCameras.count > 1 {
              Divider()
              Picker(
                tr("摄像头设备", "Camera"),
                selection: Binding(
                  get: { model.options.cameraDeviceID ?? "" },
                  set: { model.options.cameraDeviceID = $0.isEmpty ? nil : $0 }
                )
              ) {
                Text(tr("默认摄像头", "Default Camera")).tag("")
                ForEach(model.availableCameras) { cam in
                  Text(cam.name).tag(cam.id)
                }
              }.pickerStyle(.inline)
            }
          } label: {
            HStack(spacing: 4) {
              Image(systemName: "timer")
              Text(model.options.countdown == 0 ? tr("关", "Off") : "\(model.options.countdown)s")
            }
          }.menuStyle(.borderlessButton).fixedSize().help(tr("倒计时、帧率、指针、按键与摄像头", "Countdown, frame rate, pointer, keystrokes and camera"))
        }
        Divider().frame(width: compact ? 0 : 1, height: compact ? 0 : 19)
        HStack(spacing: 6) {
          forTool(.fixed, title: tr("固定", "Fixed"))
          forTool(.follow, title: tr("追踪", "Track"))
          if !model.options.masks.isEmpty {
            KeyButton(icon: "arrow.uturn.backward", title: tr("撤销上一次打码  ⌘Z", "Undo last mask  ⌘Z")) {
              model.undoMask()
            }
          }
          Divider().frame(height: 19)
          KeyButton(icon: "xmark", title: tr("取消录制", "Cancel recording")) { model.dismissSetup() }
          StartRecordingButton(waiting: model.loadingMask || model.phase == .authorizing) {
            model.start()
          }.frame(width: 104, height: 35).disabled(!model.canStart)
        }
      }
      .fixedSize().padding(.horizontal, 10).padding(.vertical, 8).shotGlass(26)
      .disabled(model.phase != .setup)
    }.padding(.horizontal, 8).padding(.bottom, 8)
  }
  private func toggle(_ value: Binding<Bool>, icon: String, name: String) -> some View {
    KeyButton(
      icon: value.wrappedValue ? icon + ".fill" : (icon == "mic" ? "mic.slash" : "speaker.slash"),
      title: name + (value.wrappedValue ? tr("已开，点击关闭", "on, click to turn off") : tr("已关，点击打开", "off, click to turn on")),
      selected: value.wrappedValue
    ) { value.wrappedValue.toggle() }
  }
  private func forTool(_ tool: ShieldTool, title: String) -> some View {
    Button {
      model.chooseShield(tool)
    } label: {
      Label(title, systemImage: tool.icon).font(.callout.weight(.medium))
        .padding(.horizontal, 6).frame(height: 31)
        .background(model.tool == tool ? Color.accentColor.opacity(0.18) : .clear, in: Capsule())
        .contentShape(Capsule())
    }.buttonStyle(PressFeedback()).help(tool.label).accessibilityLabel(tool.label)
      .accessibilityAddTraits(model.tool == tool ? .isSelected : [])
  }
}

struct FilmControls: View {
  @ObservedObject var model: MovieController
  @Environment(\.accessibilityReduceTransparency) var solid
  private var stateLabel: String {
    if model.paused { return tr("已暂停", "Paused") }
    if model.trackingHold { return tr("定格 · 寻找目标", "Frozen · Searching") }
    return model.received.count < model.options.sounds.count ? tr("等待声音…", "Waiting for audio…") : tr("正在录制", "Recording")
  }
  var body: some View {
    let waiting = model.paused || model.trackingHold
    HStack(spacing: 8) {
      if model.phase == .countdown || model.phase == .starting {
        Text(model.remaining > 0 ? "\(model.remaining)" : "•").font(
          .title3.bold().monospacedDigit()
        )
        .foregroundStyle(.red).frame(width: 31, height: 31)
        .background(Color.red.opacity(0.12), in: Circle())
        Text(model.remaining > 0 ? tr("即将开始录制", "Recording will start shortly") : (model.trackingHold ? tr("正在定位目标…", "Locating target…") : tr("正在连接画面…", "Connecting…"))).font(
          .headline)
        Spacer()
        Button(model.phase == .countdown ? (model.countdownEscape ? tr("返回调整  Esc", "Adjust  Esc") : tr("返回调整", "Adjust")) : tr("取消", "Cancel")) {
          model.stopOrShow()
        }
      } else if model.phase == .finishing {
        ProgressView().controlSize(.small)
        Text(model.options.format == .gif ? tr("正在生成 GIF…", "Exporting GIF…") : tr("正在整理录屏…", "Finishing recording…")).font(.headline)
        Spacer()
      } else {
        Circle().fill(waiting ? Color.orange : .red).frame(width: 9, height: 9)
          .padding(5).background((waiting ? Color.orange : .red).opacity(0.13), in: Circle())
        VStack(alignment: .leading, spacing: 0) {
          Text(timeLabel(model.elapsed)).monospacedDigit().font(.headline)
          Text(stateLabel).font(.caption).lineLimit(1)
            .foregroundStyle(waiting ? Color.orange : Color.secondary)
            .help(model.trackingHold ? tr("画面停在上一帧，已开启的声音仍会录制。请让目标重新出现在录制范围内。", "Video is frozen. Enabled audio continues. Bring the target back into the capture area.") : stateLabel)
        }.frame(minWidth: 74, alignment: .leading)
        Spacer(minLength: 2)
        HStack(spacing: 6) {
          ForEach(model.options.sounds) { kind in
            HStack(spacing: 2.5) {
              Image(systemName: kind.symbol).foregroundStyle(
                (kind == .microphone && model.micSilentWarning) || !model.received.contains(kind)
                  ? Color.orange : Color.primary
              )
              if model.received.contains(kind) {
                AudioLevelBars(level: model.audioLevels[kind] ?? 0)
              }
            }
            .help(
              kind == .microphone && model.micSilentWarning
                ? tr("麦克风持续无声音，请检查是否静音", "No microphone input detected. Check if muted.")
                : kind.title + (model.received.contains(kind) ? tr("已接收", "Receiving") : tr("等待音频", "Waiting for audio")))
          }
          if !model.options.masks.isEmpty {
            Image(systemName: "lock.shield.fill").foregroundStyle(irisInk)
          }
        }
        Divider().frame(height: 19)
        KeyButton(
          icon: "arrow.counterclockwise",
          title: tr("重新录制", "Restart Recording")
        ) { model.restart() }
        KeyButton(
          icon: model.paused ? "play.fill" : "pause.fill",
          title: model.paused ? tr("继续录制", "Resume Recording") : tr("暂停录制", "Pause Recording")
        ) { model.togglePause() }
        Button {
          model.stopOrShow()
        } label: {
          Label(tr("停止", "Stop"), systemImage: "stop.fill").font(.callout.weight(.semibold))
            .foregroundStyle(.white).padding(.horizontal, 13).frame(height: 31)
            .background(Color(red: 0.86, green: 0.16, blue: 0.22), in: Capsule())
            .contentShape(Capsule())
        }.buttonStyle(PressFeedback()).accessibilityLabel(tr("停止", "Stop"))
      }
    }.padding(.horizontal, 14).frame(width: 444, height: 52).shotGlass(26, solid: solid).padding(8)
  }
}
