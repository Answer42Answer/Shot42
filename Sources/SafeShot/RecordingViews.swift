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
    Section("录制范围") {
      ForEach(Action.movies) { a in
        Button {
          launch(a)
        } label: {
          HStack {
            Label(a.title, systemImage: a.symbol)
            Spacer()
            Text(BindingKey(value: a.shortcut).name).foregroundStyle(.secondary)
            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
          }.contentShape(Rectangle())
        }.buttonStyle(.plain)
      }
    }
    Section("录制默认值") {
      HStack {
        Toggle("麦克风", isOn: $microphone)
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
      }.onReceive(
        NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
      ) { _ in micStatus = AVCaptureDevice.authorizationStatus(for: .audio) }
      Toggle("系统声音", isOn: $system)
      Toggle("显示指针", isOn: Binding(get: { !noCursor }, set: { noCursor = !$0 }))
      Picker("倒计时", selection: $delay) { delayChoices }
      Picker("帧率上限", selection: $fps) {
        Text("30 fps").tag(30)
        Text("60 fps").tag(60)
      }
    }
    Section("本机隐私") {
      Text("开录前在预览上框选敏感区域。追踪丢失后画面将全部遮住，声音仍会继续录制。")
      Text("剪辑使用本机临时文件，关闭编辑器后清理。只有导出的视频会保留。").foregroundStyle(.secondary)
    }
  }
}
@ViewBuilder private var delayChoices: some View {
  ForEach([0, 3, 5, 10], id: \.self) { n in Text(n == 0 ? "关闭" : "\(n) 秒").tag(n) }
}

struct RecordingSetup: View {
  @ObservedObject var model: MovieController
  let poster: CGImage
  let target: CaptureTarget
  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 12) {
        Image(systemName: "record.circle").font(.title2).foregroundStyle(.red)
        Text(target.name).font(.title3.weight(.semibold)).lineLimit(1)
        Text("\(target.width) × \(target.height)").monospacedDigit().foregroundStyle(.secondary)
        Spacer()
        Menu("重新选择") {
          ForEach(Action.movies) { a in Button(a.title) { model.reselect(a) } }
        }.fixedSize()
      }.padding(.horizontal, 22).frame(height: 58)
      Divider()
      HStack(spacing: 0) {
        VStack(spacing: 14) {
          HStack {
            Picker("遮挡方式", selection: $model.tool) {
              ForEach([ShieldTool.fixed, .follow]) { t in Text(t.rawValue).tag(t) }
            }.labelsHidden().pickerStyle(.segmented).frame(width: 202)
            Spacer()
            Text("\(model.options.masks.count) 处").font(.callout.monospacedDigit()).foregroundStyle(
              .secondary)
            Button {
              model.options.masks.removeLast()
            } label: {
              Image(systemName: "arrow.uturn.backward")
            }.disabled(model.options.masks.isEmpty).help("撤销上一处遮挡")
          }
          ZStack {
            RoundedRectangle(cornerRadius: 15).fill(Color(nsColor: .underPageBackgroundColor))
            Image(decorative: poster, scale: 1).resizable().scaledToFit()
              .overlay {
                MaskDrawing(tool: model.tool, masks: model.options.masks) { mark in
                  model.options.masks.append(mark)
                }
              }.clipShape(Rectangle()).shadow(color: .black.opacity(0.12), radius: 9, y: 2).padding(
                14)
          }
          Label(
            model.tool == .fixed ? "在预览上拖动打码。固定框全程保留，适合账号和侧栏。" : "框住有明显特征的目标。失去追踪后，剩余画面将全黑。",
            systemImage: model.tool.icon
          )
          .font(.callout).foregroundStyle(.secondary).frame(
            maxWidth: .infinity, alignment: .leading
          ).fixedSize(horizontal: false, vertical: true)
        }.padding(20)
        Divider()
        ScrollView {
          VStack(alignment: .leading, spacing: 16) {
            Text("录制声音").font(.headline)
            audio(.microphone, $model.options.mic)
            audio(.system, $model.options.system)
            Text(model.options.system ? "包括其他应用和通知声音，录窗口时也一样。" : "仅启用你需要的声音。两路音轨可在剪辑时分别移除。")
              .font(.callout).foregroundStyle(.secondary).fixedSize(
                horizontal: false, vertical: true)
            Divider()
            Text("画面").font(.headline)
            Toggle(isOn: $model.options.cursor) {
              Label("显示鼠标指针", systemImage: "cursorarrow")
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Picker(selection: $model.options.fps) {
              Text("30 fps").tag(30)
              Text("60 fps").tag(60)
            } label: {
              Text("帧率上限").frame(width: 80, alignment: .leading)
            }
            Picker(selection: $model.options.countdown) {
              delayChoices
            } label: {
              Text("倒计时").frame(width: 80, alignment: .leading)
            }
            Divider()
            Label("仅在本机处理", systemImage: "lock.shield").font(.headline)
            Text("录前打码在编码前覆盖。未遮挡内容会写入临时文件，关闭剪辑后清理。")
              .font(.callout).foregroundStyle(.secondary).fixedSize(
                horizontal: false, vertical: true)
            if AVCaptureDevice.authorizationStatus(for: .audio) == .denied {
              Button("打开麦克风设置") {
                NSWorkspace.shared.open(
                  URL(
                    string:
                      "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!
                )
              }
            }
          }.toggleStyle(.switch).controlSize(.small).padding(20)
        }.frame(width: 246)
      }
      Divider()
      HStack(spacing: 14) {
        if !model.message.isEmpty {
          Text(model.message).font(.callout).foregroundStyle(.orange).lineLimit(3).textSelection(
            .enabled)
        } else {
          Text(model.options.masks.isEmpty ? "尚未添加遮挡" : "已设置 \(model.options.masks.count) 处遮挡")
            .foregroundStyle(.secondary)
        }
        Spacer()
        Button("取消") { model.dismissSetup() }.keyboardShortcut(.cancelAction)
        Button {
          model.start()
        } label: {
          Label("开始录制", systemImage: "record.circle.fill")
        }
        .keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent).tint(.red)
      }.controlSize(.large).padding(.horizontal, 20).frame(height: 70)
    }.disabled(model.phase != .setup).tint(iris)
  }
  func audio(_ kind: SoundSource, _ binding: Binding<Bool>) -> some View {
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
        Text(model.remaining > 0 ? "\(model.remaining)" : "•").font(.title.bold().monospacedDigit())
          .foregroundStyle(.red).frame(width: 28)
        Text(model.remaining > 0 ? "即将开始录制" : "正在连接画面…").font(.headline)
        Spacer()
        Button("取消") { model.stopOrShow() }
      } else if model.phase == .finishing {
        ProgressView().controlSize(.small)
        Text("正在整理录屏…").font(.headline)
        Spacer()
      } else {
        Circle().fill(model.paused ? Color.orange : .red).frame(width: 10, height: 10)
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
            .foregroundStyle(model.blocked ? Color.orange : iris)
        }
        Divider().frame(height: 19)
        Button {
          model.togglePause()
        } label: {
          Image(systemName: model.paused ? "play.fill" : "pause.fill").frame(width: 22, height: 22)
        }.accessibilityLabel(model.paused ? "继续录制" : "暂停录制")
        Button {
          model.stopOrShow()
        } label: {
          Label("停止", systemImage: "stop.fill")
        }.buttonStyle(.borderedProminent).tint(.red)
      }
    }.padding(.horizontal, 16).frame(width: 380, height: 52).shotGlass(26, solid: solid).padding(8)
  }
}
