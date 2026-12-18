import AVFoundation
import SwiftUI

enum ShieldTool: String, CaseIterable, Identifiable {
  case watch = "预览"
  case fixed = "固定打码"
  case follow = "追踪打码"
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

struct RecordingPreferences: View {
  let launch: (Action) -> Void
  @State var micStatus = AVCaptureDevice.authorizationStatus(for: .audio)
  @AppStorage("filmMic") var microphone = false
  @AppStorage("filmSound") var system = false
  @AppStorage("filmNoCursor") var noCursor = false
  @AppStorage("filmDelay") var delay = 3
  @AppStorage("filmRate") var fps = 30
  var body: some View {
    SettingsCard("录制范围", "record.circle") {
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
    SettingsCard("录制默认值", "slider.horizontal.3") {
      HStack {
        Text("麦克风")
        Spacer()
        if micStatus == .notDetermined {
          Button("允许麦克风…") {
            Task {
              _ = await AVCaptureDevice.requestAccess(for: .audio)
              micStatus = AVCaptureDevice.authorizationStatus(for: .audio)
            }
          }
        } else if micStatus == .authorized {
          Label("已授权", systemImage: "checkmark.circle.fill").font(.caption).foregroundStyle(
            .secondary)
        } else {
          Button("打开系统设置") {
            NSWorkspace.shared.open(
              URL(
                string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone"
              )!)
          }
        }
        Toggle("麦克风", isOn: $microphone).labelsHidden()
      }.onReceive(
        NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
      ) { _ in micStatus = AVCaptureDevice.authorizationStatus(for: .audio) }
      SettingSwitch("系统声音", isOn: $system)
      SettingSwitch("显示指针", isOn: Binding(get: { !noCursor }, set: { noCursor = !$0 }))
      SettingRow("倒计时") {
        Picker("倒计时", selection: $delay) { delayChoices }.pickerStyle(.segmented)
      }
      SettingRow("帧率上限") {
        Picker("帧率上限", selection: $fps) {
          Text("30 fps").tag(30)
          Text("60 fps").tag(60)
        }.pickerStyle(.segmented)
      }
    }
    SettingsCard("本机隐私", "lock.shield") {
      Text("在录屏工具栏选固定或追踪打码，直接在目标画面上框选。目标暂时消失时画面会定格，找回后继续。")
      Text("剪辑使用本机临时文件，关闭编辑器后清理。只有导出的视频会保留。").foregroundStyle(.secondary)
    }
  }
}
@ViewBuilder private var delayChoices: some View {
  ForEach([0, 3, 5, 10], id: \.self) { n in Text(n == 0 ? "关闭" : "\(n) 秒").tag(n) }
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
            Text(tool.rawValue).font(.system(size: 12, weight: .medium))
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
        .buttonStyle(PressFeedback()).accessibilityLabel(tool.rawValue)
        .accessibilityAddTraits(tool == selection ? .isSelected : [])
      }
    }.padding(4).shotGlass(19)
  }
}

struct ShieldCount: View {
  let count: Int
  var body: some View {
    Label("已遮挡 \(count) 处", systemImage: "lock.shield.fill").labelStyle(.titleAndIcon)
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
    let width = min(740, visible.width - 16)
    let height: CGFloat = width < 730 ? 178 : 128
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
    button.title = waiting ? "准备中…" : "开始录制"
    button.toolTip = button.isEnabled ? "开始录制  ↩" : "请先完成当前操作"
    button.setAccessibilityLabel(button.title)
    button.needsDisplay = true
  }
}

struct RecordingSetup: View {
  @ObservedObject var model: MovieController
  let name: String
  let compact: Bool

  private var hint: String {
    if !model.message.isEmpty { return model.message }
    if model.phase == .authorizing { return "正在确认录制权限…" }
    if model.loadingMask { return "正在获取当前画面…" }
    if model.drawingMask { return "松开鼠标完成打码" }
    if model.needsMask {
      return model.tool == .follow
        ? "请框选要追踪的内容，或按 Esc 返回" : "请框选固定打码范围，或按 Esc 返回"
    }
    if model.tool != .watch { return "可继续框选，按 Esc 返回实况，按回车开始录制" }
    if !model.options.masks.isEmpty { return "已锁定录制范围，按 ⌘Z 逐次撤销打码后可调整" }
    if model.options.system { return "系统声音会包含其他应用和通知的声音。" }
    if model.canAdjust { return "拖动框内移动，拖动边角缩放，回车开始录制" }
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
          } label: {
            Text(name).lineLimit(1).truncationMode(.middle).frame(maxWidth: 100)
          }.menuStyle(.borderlessButton).fixedSize()
            .disabled(!model.options.masks.isEmpty || model.loadingMask)
            .help(model.options.masks.isEmpty ? "重新选择录制范围" : "撤销打码后可重新选择范围")
          Divider().frame(height: 19)
          toggle($model.options.mic, icon: "mic", name: "麦克风")
          toggle($model.options.system, icon: "speaker.wave.2", name: "系统声音")
          Menu {
            Picker("倒计时", selection: $model.options.countdown) { delayChoices }
              .pickerStyle(.inline)
            Divider()
            Picker("帧率", selection: $model.options.fps) {
              Text("30 fps").tag(30)
              Text("60 fps").tag(60)
            }.pickerStyle(.inline)
            Toggle("显示指针", isOn: $model.options.cursor)
          } label: {
            HStack(spacing: 4) {
              Image(systemName: "timer")
              Text(model.options.countdown == 0 ? "关" : "\(model.options.countdown)s")
            }
          }.menuStyle(.borderlessButton).fixedSize().help("倒计时、帧率和指针")
        }
        Divider().frame(width: compact ? 0 : 1, height: compact ? 0 : 19)
        HStack(spacing: 6) {
          forTool(.fixed, title: "固定")
          forTool(.follow, title: "追踪")
          if !model.options.masks.isEmpty {
            KeyButton(icon: "arrow.uturn.backward", title: "撤销上一次打码  ⌘Z") {
              model.undoMask()
            }
          }
          Divider().frame(height: 19)
          KeyButton(icon: "xmark", title: "取消录制") { model.dismissSetup() }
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
      title: name + (value.wrappedValue ? "已开，点击关闭" : "已关，点击打开"),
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
    }.buttonStyle(PressFeedback()).help(tool.rawValue).accessibilityLabel(tool.rawValue)
      .accessibilityAddTraits(model.tool == tool ? .isSelected : [])
  }
}

struct FilmControls: View {
  @ObservedObject var model: MovieController
  @Environment(\.accessibilityReduceTransparency) var solid
  private var stateLabel: String {
    if model.paused { return "已暂停" }
    if model.trackingHold { return "定格 · 寻找目标" }
    return model.received.count < model.options.sounds.count ? "等待声音…" : "正在录制"
  }
  var body: some View {
    let waiting = model.paused || model.trackingHold
    HStack(spacing: 12) {
      if model.phase == .countdown || model.phase == .starting {
        Text(model.remaining > 0 ? "\(model.remaining)" : "•").font(
          .title3.bold().monospacedDigit()
        )
        .foregroundStyle(.red).frame(width: 31, height: 31)
        .background(Color.red.opacity(0.12), in: Circle())
        Text(model.remaining > 0 ? "即将开始录制" : (model.trackingHold ? "正在定位目标…" : "正在连接画面…")).font(
          .headline)
        Spacer()
        Button(model.phase == .countdown ? (model.countdownEscape ? "返回调整  Esc" : "返回调整") : "取消") {
          model.stopOrShow()
        }
      } else if model.phase == .finishing {
        ProgressView().controlSize(.small)
        Text("正在整理录屏…").font(.headline)
        Spacer()
      } else {
        Circle().fill(waiting ? Color.orange : .red).frame(width: 9, height: 9)
          .padding(5).background((waiting ? Color.orange : .red).opacity(0.13), in: Circle())
        VStack(alignment: .leading, spacing: 0) {
          Text(timeLabel(model.elapsed)).monospacedDigit().font(.headline)
          Text(stateLabel).font(.caption).lineLimit(1)
            .foregroundStyle(waiting ? Color.orange : Color.secondary)
            .help(model.trackingHold ? "画面停在上一帧，已开启的声音仍会录制。请让目标重新出现在录制范围内。" : stateLabel)
        }.frame(minWidth: 70, alignment: .leading)
        Spacer(minLength: 2)
        ForEach(model.options.sounds) { kind in
          Image(systemName: kind.symbol).foregroundStyle(
            model.received.contains(kind) ? Color.primary : Color.orange
          )
          .help(kind.title + (model.received.contains(kind) ? "已接收" : "等待音频"))
        }
        if !model.options.masks.isEmpty {
          Image(systemName: "lock.shield.fill").foregroundStyle(irisInk)
        }
        Divider().frame(height: 19)
        KeyButton(
          icon: model.paused ? "play.fill" : "pause.fill",
          title: model.paused ? "继续录制" : "暂停录制"
        ) { model.togglePause() }
        Button {
          model.stopOrShow()
        } label: {
          Label("停止", systemImage: "stop.fill").font(.callout.weight(.semibold))
            .foregroundStyle(.white).padding(.horizontal, 14).frame(height: 31)
            .background(Color(red: 0.86, green: 0.16, blue: 0.22), in: Capsule())
            .contentShape(Capsule())
        }.buttonStyle(PressFeedback()).accessibilityLabel("停止")
      }
    }.padding(.horizontal, 16).frame(width: 380, height: 52).shotGlass(26, solid: solid).padding(8)
  }
}
