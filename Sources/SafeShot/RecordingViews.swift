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
          Rectangle().fill(Color(red: 0.09, green: 0.08, blue: 0.14))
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
          Rectangle().fill(Color.black.opacity(0.9)).overlay(
            Rectangle().strokeBorder(.white, style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
          )
          .frame(width: r.width, height: r.height).offset(x: r.minX, y: r.minY)
        }
      }.contentShape(Rectangle())
        .gesture(
          DragGesture(minimumDistance: 2).onChanged { e in
            draft = box(e, w, h)
          }.onEnded { e in
            draft = nil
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
      Text("开录前在预览上框选敏感区域。追踪丢失后画面将全部遮住，声音仍会继续录制。")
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

struct RecordingSetup: View {
  @ObservedObject var model: MovieController
  let poster: CGImage
  let name: String

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 10) {
        VStack(alignment: .leading, spacing: 2) {
          Text(name).font(.headline).lineLimit(1).truncationMode(.middle)
          Text("\(poster.width) × \(poster.height)").font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
        }
        Spacer()
        Menu {
          ForEach(Action.movies) { a in
            Button {
              model.reselect(a)
            } label: {
              Label(a.title, systemImage: a.symbol)
            }
          }
        } label: {
          Label("重新选择", systemImage: "arrow.triangle.2.circlepath")
        }.fixedSize()
      }.padding(.leading, 94).padding(.trailing, 22).frame(height: 56).panelSurface()
      Divider()
      HStack(spacing: 0) {
        preview
        ScrollView { inspector.padding(18) }.frame(width: 270)
          .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
          .shotGlass(22).padding(.trailing, 12).padding(.vertical, 12)
      }
      Divider()
      footer
    }
    .background { StudioMat() }
    .disabled(model.phase != .setup)
    .tint(irisInk)
  }
  private var preview: some View {
    VStack(spacing: 16) {
      HStack(spacing: 12) {
        ShieldPicker(selection: $model.tool)
        Spacer()
        if !model.options.masks.isEmpty {
          ShieldCount(count: model.options.masks.count)
        }
        KeyButton(icon: "arrow.uturn.backward", title: "撤销遮挡  ⌘Z") {
          if !model.options.masks.isEmpty { model.options.masks.removeLast() }
        }.disabled(model.options.masks.isEmpty).keyboardShortcut("z", modifiers: .command)
      }
      ZStack {
        Color.clear
        Image(decorative: poster, scale: 1).resizable().scaledToFit()
          .overlay {
            MaskDrawing(tool: model.tool, masks: model.options.masks) { mark in
              model.options.masks.append(mark)
            }
          }
          .clipShape(Rectangle()).shadow(color: .black.opacity(0.14), radius: 12, y: 4)
      }
      Label(
        model.tool == .fixed ? "拖动框选要遮住的内容，固定框会保留到录制结束。" : "框住特征明显的目标。跟丢后，后续画面会全部遮挡，声音继续录制。",
        systemImage: model.tool == .fixed ? "cursorarrow.motionlines" : "scope"
      )
      .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }.padding(.horizontal, 24).padding(.vertical, 18)
  }

  private var inspector: some View {
    VStack(alignment: .leading, spacing: 18) {
      Text("声音").font(.headline)
      audio(.microphone, $model.options.mic)
      audio(.system, $model.options.system)
      Text(model.options.system ? "录制窗口时也会收录其他应用和通知的声音。" : "两路声音可在剪辑时分别关闭。")
        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      if AVCaptureDevice.authorizationStatus(for: .audio) == .denied && model.options.mic {
        Button("打开麦克风设置") {
          NSWorkspace.shared.open(
            URL(
              string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!
          )
        }
      }
      Divider()
      Text("画面").font(.headline)
      Toggle(isOn: $model.options.cursor) {
        Label("显示鼠标指针", systemImage: "cursorarrow").frame(maxWidth: .infinity, alignment: .leading)
      }
      HStack {
        Label("帧率上限", systemImage: "speedometer")
        Spacer()
        Picker("帧率上限", selection: $model.options.fps) {
          Text("30 fps").tag(30)
          Text("60 fps").tag(60)
        }.labelsHidden().pickerStyle(.segmented).tint(iris).fixedSize()
      }
      HStack {
        Label("倒计时", systemImage: "timer")
        Spacer()
        Picker("倒计时", selection: $model.options.countdown) {
          ForEach([0, 3, 5, 10], id: \.self) { n in Text(n == 0 ? "关" : "\(n)s").tag(n) }
        }.labelsHidden().pickerStyle(.segmented).tint(iris).controlSize(.small).fixedSize()
      }
      Divider()
      VStack(alignment: .leading, spacing: 8) {
        Label("仅在本机处理", systemImage: "lock.shield").font(.subheadline.weight(.semibold))
        Text("录前打码在编码前生效。其余画面和所选声音会写入临时文件，关闭剪辑后清理。")
          .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      }
    }.toggleStyle(.switch)
  }
  private var footer: some View {
    HStack(spacing: 14) {
      if !model.message.isEmpty {
        Label(model.message, systemImage: "exclamationmark.triangle.fill")
          .font(.callout).foregroundStyle(.orange).lineLimit(3).textSelection(.enabled)
      } else {
        Label(
          soundSummary, systemImage: model.options.sounds.isEmpty ? "speaker.slash" : "waveform"
        )
        .foregroundStyle(.secondary)
        Divider().frame(height: 15)
        Text(model.options.countdown == 0 ? "立即开始" : "\(model.options.countdown) 秒后开始")
          .foregroundStyle(.secondary)
      }
      Spacer()
      Button("取消") { model.dismissSetup() }.keyboardShortcut(.cancelAction).buttonStyle(.plain)
      Button {
        model.start()
      } label: {
        Label("开始录制", systemImage: "record.circle.fill").fontWeight(.semibold)
          .padding(.horizontal, 6)
      }.keyboardShortcut(.defaultAction).controlSize(.large).mainAction(
        Color(red: 0.86, green: 0.16, blue: 0.22))
    }.padding(.horizontal, 24).frame(height: 68).panelSurface()
  }
  private var soundSummary: String {
    model.options.sounds.isEmpty
      ? "无声录制" : model.options.sounds.map(\.title).joined(separator: " + ")
  }
  private func audio(_ kind: SoundSource, _ binding: Binding<Bool>) -> some View {
    Toggle(isOn: binding) {
      Label(kind.title, systemImage: kind.symbol).frame(maxWidth: .infinity, alignment: .leading)
    }
  }
}

struct FilmControls: View {
  @ObservedObject var model: MovieController
  @Environment(\.accessibilityReduceTransparency) var solid
  private var stateLabel: String {
    if model.blocked { return "已全屏遮挡" }
    if model.paused { return "已暂停" }
    return model.received.count < model.options.sounds.count ? "等待声音…" : "正在录制"
  }
  var body: some View {
    HStack(spacing: 12) {
      if model.phase == .countdown || model.phase == .starting {
        Text(model.remaining > 0 ? "\(model.remaining)" : "•").font(
          .title3.bold().monospacedDigit()
        )
        .foregroundStyle(.red).frame(width: 31, height: 31)
        .background(Color.red.opacity(0.12), in: Circle())
        Text(model.remaining > 0 ? "即将开始录制" : "正在连接画面…").font(.headline)
        Spacer()
        Button("取消") { model.stopOrShow() }
      } else if model.phase == .finishing {
        ProgressView().controlSize(.small)
        Text("正在整理录屏…").font(.headline)
        Spacer()
      } else {
        Circle().fill(model.paused ? Color.orange : .red).frame(width: 9, height: 9)
          .padding(5).background((model.paused ? Color.orange : .red).opacity(0.13), in: Circle())
        VStack(alignment: .leading, spacing: 0) {
          Text(timeLabel(model.elapsed)).monospacedDigit().font(.headline)
          Text(stateLabel).font(.caption)
            .foregroundStyle(model.blocked ? Color.orange : .secondary)
        }.frame(minWidth: 70, alignment: .leading)
        Spacer(minLength: 2)
        ForEach(model.options.sounds) { kind in
          Image(systemName: kind.symbol).foregroundStyle(
            model.received.contains(kind) ? Color.primary : Color.orange
          )
          .help(kind.title + (model.received.contains(kind) ? "已接收" : "等待音频"))
        }
        if !model.options.masks.isEmpty {
          Image(systemName: model.blocked ? "exclamationmark.shield.fill" : "lock.shield.fill")
            .foregroundStyle(model.blocked ? Color.orange : irisInk)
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
