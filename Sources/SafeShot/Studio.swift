import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

@MainActor final class StudioModel: ObservableObject {
  let take: FilmTake
  let size: CGSize
  let player = AVPlayer()
  private var mix: FilmMix
  private var history = [FilmEdits]()
  private var observer: Any?
  private var task: Task<Void, Never>?
  private var previewJob: Task<Void, Never>?
  @Published private(set) var thumbnails = [CGImage]()
  @Published private(set) var edits: FilmEdits
  @Published var time = 0.0
  @Published var playing = false
  @Published var lower = 0.0
  @Published var upper = 0.0
  @Published var tool = ShieldTool.watch
  @Published var job = ""
  @Published var progress = 0.0
  @Published var warning = ""
  @Published var saved = false
  @Published var scrubbing = false
  var busy: Bool { !job.isEmpty }
  var duration: Double { edits.duration }
  var canUndo: Bool { !history.isEmpty }
  var canCut: Bool { upper - lower > 0.01 && upper - lower < duration - 0.01 }
  var totalMasks: Int { take.shields + edits.masks.count + edits.tracks.count }
  var notice: String {
    if !warning.isEmpty { return warning }
    if edits.tracks.contains(where: { $0.lostAt != nil }) { return "目标已丢失，后续画面已全部遮挡。请检查声音和接缝。" }
    return take.warnings.joined(separator: " ")
  }
  static func create(_ take: FilmTake) async throws -> StudioModel {
    let asset = AVURLAsset(url: take.workspace.source)
    guard let track = try await asset.loadTracks(withMediaType: .video).first else {
      throw ShotError.lost
    }
    let size = try await track.load(.naturalSize)
    let duration = try await track.load(.timeRange).duration.seconds
    guard duration.isFinite, duration > 0 else { throw FilmError("录制时间过短。") }
    let edits = FilmEdits(duration: duration, audio: Set(take.audio.map(\.kind)))
    let mix = try await FilmMix.make(take, edits)
    return StudioModel(take: take, size: size, mix: mix, edits: edits)
  }
  private init(take: FilmTake, size: CGSize, mix: FilmMix, edits: FilmEdits) {
    self.take = take
    self.size = size
    self.mix = mix
    self.edits = edits
    upper = edits.duration
    player.actionAtItemEnd = .pause
    player.replaceCurrentItem(with: mix.playerItem())
    observer = player.addPeriodicTimeObserver(
      forInterval: CMTime(value: 1, timescale: 24), queue: .main
    ) { [weak self] t in
      Task { @MainActor in
        guard let self, !self.scrubbing, self.playing, t.seconds.isFinite else { return }
        self.time = min(self.duration, max(0, t.seconds))
        if self.time >= self.duration - 0.018 || self.player.currentItem?.status == .failed {
          self.pause()
        }
      }
    }
    refreshStrip()
  }
  private func clearStrip() {
    previewJob?.cancel()
    previewJob = nil
    thumbnails = []
  }
  private func refreshStrip() {
    previewJob = Task { [weak self, mix] in
      guard let images = try? await mix.strip(count: 14), !Task.isCancelled else { return }
      self?.thumbnails = images
    }
  }
  func close() {
    clearStrip()
    task?.cancel()
    player.pause()
    if let observer {
      player.removeTimeObserver(observer)
      self.observer = nil
    }
    player.replaceCurrentItem(with: nil)
  }
  func pause() {
    player.pause()
    playing = false
  }
  func seek(_ t: Double) {
    pause()
    time = min(duration, max(0, t))
    player.seek(
      to: filmTime(min(time, max(0, duration - 0.001))), toleranceBefore: .zero,
      toleranceAfter: .zero)
  }
  func play() {
    if playing {
      pause()
      return
    }
    tool = .watch
    if time >= duration - 0.025 { seek(0) }
    playing = true
    player.play()
  }
  func choose(_ tool: ShieldTool) {
    pause()
    self.tool = tool
    if tool == .follow { seek(0) }
  }
  func cut(keep: Bool) {
    var next = edits
    do {
      try next.apply(lower, upper, keep: keep)
      change(next, at: keep ? 0 : max(0, lower - 0.25))
    } catch { warning = error.localizedDescription }
  }
  func toggleSound(_ kind: SoundSource) {
    var next = edits
    if next.enabled.contains(kind) { next.enabled.remove(kind) } else { next.enabled.insert(kind) }
    change(next, at: time)
  }
  func undo() {
    if let last = history.last { change(last, at: time, undo: true) }
  }
  func addMask(_ mask: FilmMask) {
    if !mask.follows {
      var next = edits
      next.masks.append(mask)
      change(next, at: time)
    } else {
      guard time < 0.025 else {
        seek(0)
        warning = "请在首帧框选需要追踪的目标。"
        return
      }
      change(edits, at: 0, follow: mask.rect)
    }
  }
  private func change(
    _ proposed: FilmEdits, at location: Double, undo: Bool = false, follow: CGRect? = nil
  ) {
    guard !busy else { return }
    pause()
    warning = ""
    progress = 0
    clearStrip()
    job = follow == nil ? "更新预览" : "正在本机追踪"
    task = Task { [self] in
      defer {
        job = ""
        task = nil
        refreshStrip()
      }
      do {
        var next = proposed
        if let follow {
          let path = try await ShieldPath.analyze(
            take.workspace.source, box: follow, from: proposed.sourceTime(0)
          ) { [weak self] p in
            Task { @MainActor in self?.progress = p }
          }
          next.tracks.append(path)
        }
        let newMix = try await FilmMix.make(take, next)
        try Task.checkCancellation()
        if undo {
          _ = history.popLast()
        } else {
          history.append(edits)
          if history.count > 50 { history.removeFirst() }
        }
        saved = false
        edits = next
        mix = newMix
        player.replaceCurrentItem(with: newMix.playerItem())
        lower = 0
        upper = next.duration
        tool = .watch
        seek(location)
      } catch is CancellationError { warning = "操作已取消，保留之前的剪辑。" } catch {
        warning = error.localizedDescription
      }
    }
  }
  func cancel() { task?.cancel() }
  func export() {
    guard !busy else { return }
    pause()
    let panel = NSSavePanel()
    panel.allowedContentTypes = [.mpeg4Movie]
    panel.nameFieldStringValue =
      "Safe Shot "
      + Date.now.formatted(.iso8601.year().month().day().time(includingFractionalSeconds: false))
      .replacingOccurrences(of: ":", with: "-") + ".mp4"
    panel.directoryURL = ExportSettings.directory
    guard panel.runModal() == .OK, let url = panel.url else { return }
    let temp = take.workspace.folder.appendingPathComponent(UUID().uuidString + ".mp4")
    progress = 0
    job = "正在导出 MP4"
    warning = ""
    task = Task { [self] in
      defer {
        job = ""
        task = nil
        try? FileManager.default.removeItem(at: temp)
      }
      do {
        try await mix.export(to: temp) { [weak self] fraction in
          Task { @MainActor in self?.progress = fraction }
        }
        try Task.checkCancellation()
        try await Task.detached(priority: .utility) {
          let fm = FileManager.default
          let staged = url.deletingLastPathComponent().appendingPathComponent(
            ".safeshot-" + UUID().uuidString + ".mp4")
          defer { try? fm.removeItem(at: staged) }
          try fm.copyItem(at: temp, to: staged)
          if fm.fileExists(atPath: url.path) {
            _ = try fm.replaceItemAt(url, withItemAt: staged)
          } else {
            try fm.moveItem(at: staged, to: url)
          }
        }.value
        saved = true
      } catch is CancellationError { warning = "已取消导出。" } catch {
        warning = error.localizedDescription
      }
    }
  }
}

private final class FilmSurface: NSView {
  let surface = AVPlayerLayer()
  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    wantsLayer = true
    layer = surface
    surface.videoGravity = .resizeAspect
  }
  required init?(coder: NSCoder) { fatalError() }
}
private struct PlayerPane: NSViewRepresentable {
  let player: AVPlayer
  func makeNSView(context: Context) -> FilmSurface {
    let view = FilmSurface(frame: .zero)
    view.surface.player = player
    return view
  }
  func updateNSView(_ view: FilmSurface, context: Context) { view.surface.player = player }
  static func dismantleNSView(_ nsView: FilmSurface, coordinator: ()) {
    nsView.surface.player = nil
  }
}

private struct Timeline: View {
  @ObservedObject var model: StudioModel
  @State private var dragging: Int?
  var body: some View {
    GeometryReader { geo in
      let width = max(1, geo.size.width)
      let factor = width / model.duration
      let a = model.lower * factor
      let b = model.upper * factor
      ZStack(alignment: .topLeading) {
        RoundedRectangle(cornerRadius: 9).fill(.primary.opacity(0.055))
        if !model.thumbnails.isEmpty {
          let count = model.thumbnails.count
          HStack(spacing: 1) {
            ForEach(0..<count, id: \.self) { index in
              Image(decorative: model.thumbnails[index], scale: 1)
                .resizable().scaledToFill()
                .frame(width: max(1, (width + 1) / CGFloat(count) - 1), height: 40)
                .clipped()
            }
          }
          .overlay(alignment: .leading) { Color.black.opacity(0.52).frame(width: max(0, a)) }
          .overlay(alignment: .trailing) {
            Color.black.opacity(0.52).frame(width: max(0, width - b))
          }
          .clipShape(RoundedRectangle(cornerRadius: 7))
          .allowsHitTesting(false)
        }
        RoundedRectangle(cornerRadius: 7).fill(iris.opacity(model.thumbnails.isEmpty ? 0.17 : 0.06))
          .overlay(
            RoundedRectangle(cornerRadius: 7).strokeBorder(iris.opacity(0.88), lineWidth: 1.5)
          )
          .frame(width: max(1, b - a)).offset(x: a)
        Canvas { context, size in
          for i in 1..<80 where model.thumbnails.isEmpty {
            let x = size.width * CGFloat(i) / 80
            let h: CGFloat = i % 10 == 0 ? 19 : 7
            context.fill(
              Path(CGRect(x: x, y: (size.height - h) / 2, width: 1, height: h)),
              with: .color(.secondary.opacity(0.43)))
          }
          var cursor = 0.0
          for span in model.edits.spans.dropLast() {
            cursor += span.length
            context.fill(
              Path(CGRect(x: cursor * factor - 1, y: 0, width: 2, height: size.height)),
              with: .color(.orange))
          }
        }
        ForEach([a, b], id: \.self) { x in
          RoundedRectangle(cornerRadius: 4).fill(iris).frame(width: 11)
            .overlay(Capsule().fill(.white.opacity(0.85)).frame(width: 2, height: 14))
            .offset(x: x - 5.5)
        }
        Capsule().fill(.primary).frame(width: 2, height: 48)
          .overlay(Capsule().stroke(.background, lineWidth: 1))
          .overlay(alignment: .top) {
            Circle().fill(.primary).frame(width: 9, height: 9).offset(y: -3)
          }
          .offset(x: model.time * factor - 1, y: -4).allowsHitTesting(false)
      }.contentShape(Rectangle().inset(by: -6))
        .gesture(
          DragGesture(minimumDistance: 0).onChanged { event in
            if dragging == nil {
              let x = event.startLocation.x
              dragging = min(abs(a - x), abs(b - x)) <= 10 ? (abs(a - x) < abs(b - x) ? 0 : 1) : 2
              model.scrubbing = true
            }
            let time = min(model.duration, max(0, event.location.x / factor))
            let gap = min(0.04, model.duration / 2)
            if dragging == 0 {
              model.lower = max(0, min(time, model.upper - gap))
              model.seek(model.lower)
            } else if dragging == 1 {
              model.upper = min(model.duration, max(time, model.lower + gap))
              model.seek(model.upper)
            } else {
              model.seek(time)
            }
          }.onEnded { _ in
            dragging = nil
            model.scrubbing = false
          })
    }.frame(height: 40).padding(.horizontal, 6).padding(.vertical, 5)
  }
}
struct StudioView: View {
  @ObservedObject var model: StudioModel
  @Environment(\.accessibilityReduceTransparency) private var solid
  var body: some View {
    ZStack {
      VStack(spacing: 0) {
        top
        Divider()
        ZStack {
          Color(nsColor: .underPageBackgroundColor)
          PlayerPane(player: model.player)
            .aspectRatio(model.size, contentMode: .fit)
            .overlay { MaskDrawing(tool: model.tool, add: model.addMask) }
            .clipShape(Rectangle()).shadow(color: .black.opacity(0.16), radius: 8, y: 3).padding(16)
        }
        Divider()
        VStack(spacing: 11) {
          HStack(spacing: 12) {
            Text(
              timeLabel(model.time, decimal: true) + " / "
                + timeLabel(model.duration, decimal: true)
            ).monospacedDigit().font(.callout)
            Spacer()
            Button {
              model.seek(model.time - 1 / Double(model.take.fps))
            } label: {
              Image(systemName: "backward.frame")
            }.help("上一帧").keyboardShortcut(.leftArrow, modifiers: [])
            Button {
              model.play()
            } label: {
              Image(systemName: model.playing ? "pause.fill" : "play.fill").frame(width: 22)
            }.keyboardShortcut(.space, modifiers: []).accessibilityLabel(
              model.playing ? "暂停播放" : "播放")
            Button {
              model.seek(model.time + 1 / Double(model.take.fps))
            } label: {
              Image(systemName: "forward.frame")
            }.help("下一帧").keyboardShortcut(.rightArrow, modifiers: [])
            Spacer()
            ForEach(model.take.audio, id: \.kind) { track in
              let kind = track.kind
              Button {
                model.toggleSound(kind)
              } label: {
                Label(
                  kind.title,
                  systemImage: model.edits.enabled.contains(kind)
                    ? kind.symbol : kind == .system ? "speaker.slash.fill" : "mic.slash.fill")
              }.foregroundStyle(model.edits.enabled.contains(kind) ? Color.primary : .secondary)
                .help("切换导出音轨")
            }
            if model.take.audio.isEmpty {
              Label("无音轨", systemImage: "speaker.slash").foregroundStyle(.secondary)
            }
          }
          Timeline(model: model)
          HStack(spacing: 10) {
            Text(
              timeLabel(model.lower, decimal: true) + " – " + timeLabel(model.upper, decimal: true)
            ).monospacedDigit().foregroundStyle(.secondary)
            Button("设为起点") { model.lower = min(model.time, max(0, model.upper - 0.04)) }
              .keyboardShortcut("i", modifiers: [])
            Button("设为终点") {
              model.upper = max(model.time, min(model.duration, model.lower + 0.04))
            }.keyboardShortcut("o", modifiers: [])
            Button("全选") {
              model.lower = 0
              model.upper = model.duration
            }
            Spacer()
            Button("保留选段") { model.cut(keep: true) }.disabled(!model.canCut)
            Button {
              model.cut(keep: false)
            } label: {
              Label("删除选段", systemImage: "scissors")
            }.disabled(!model.canCut)
          }
          HStack {
            if !model.notice.isEmpty {
              Label(model.notice, systemImage: "exclamationmark.triangle.fill").foregroundStyle(
                .orange
              ).lineLimit(2).help(model.notice)
            } else {
              Text(hint).foregroundStyle(.secondary)
            }
            Spacer()
            if model.saved {
              Label("已导出", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            }
          }.font(.callout).frame(minHeight: 18)
        }.padding(.horizontal, 24).padding(.vertical, 14)
      }.disabled(model.busy)
      if model.busy {
        Color(nsColor: .windowBackgroundColor).opacity(0.95)
        VStack(spacing: 16) {
          Text(model.job).font(.headline)
          ProgressView(value: model.progress).frame(width: 235)
          Button("取消") { model.cancel() }
        }.padding(26).shotGlass(20, solid: solid)
      }
    }.tint(iris)
  }
  var top: some View {
    HStack(spacing: 14) {
      Button {
        model.undo()
      } label: {
        Image(systemName: "arrow.uturn.backward")
      }.disabled(!model.canUndo).help("撤销剪辑").keyboardShortcut("z", modifiers: .command)
      Divider().frame(height: 18)
      Picker("工具", selection: Binding(get: { model.tool }, set: { model.choose($0) })) {
        ForEach(ShieldTool.allCases) { tool in Text(tool.rawValue).tag(tool) }
      }.labelsHidden().pickerStyle(.segmented).frame(width: 265)
      if model.totalMasks > 0 {
        Label("\(model.totalMasks) 处", systemImage: "lock.shield.fill").font(.callout)
          .foregroundStyle(iris)
      }
      Spacer()
      Text("\(Int(model.size.width)) × \(Int(model.size.height))").font(.callout.monospacedDigit())
        .foregroundStyle(.secondary)
      Button {
        model.export()
      } label: {
        Label("导出 MP4", systemImage: "square.and.arrow.up")
      }.keyboardShortcut("s", modifiers: .command)
        .buttonStyle(.borderedProminent).tint(iris).controlSize(.large)
    }.padding(.horizontal, 20).frame(height: 60)
  }
  var hint: String {
    switch model.tool {
    case .fixed: return "拖动框选敏感信息。固定打码会覆盖整条时间线。"
    case .follow: return "已定位到首帧。拖动框选有明显特征的目标，追踪丢失后会遮住全屏。"
    case .watch:
      return model.edits.tracks.isEmpty
        ? "拖动两端选择片段，点击时间轴定位。关闭后清理临时录屏。" : "请逐段复核自动追踪效果，尤其是重叠、跳变和遮挡处。"
    }
  }
}
