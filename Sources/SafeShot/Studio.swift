import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

@MainActor final class StudioModel: ObservableObject {
  let take: FilmTake
  let size: CGSize
  let player = AVPlayer()
  private var mix: FilmMix
  private struct Snapshot {
    var edits: FilmEdits
    var lower, upper, time: Double
    var revision: UUID
  }
  private enum Transition { case edit, undo, redo }
  private var revision = UUID()
  private var snapshot: Snapshot {
    Snapshot(edits: edits, lower: lower, upper: upper, time: time, revision: revision)
  }
  private var history = [Snapshot]()
  private var future = [Snapshot]()
  private var observer: Any?
  private var task: Task<Void, Never>?
  private var previewJob: Task<Void, Never>?
  @Published private(set) var thumbnails = [CGImage]()
  @Published private(set) var edits: FilmEdits
  @Published private(set) var reviewGaps = [TrackingGap]()
  @Published var time = 0.0
  @Published var playing = false
  @Published var lower = 0.0
  @Published var upper = 0.0
  @Published var tool = ShieldTool.watch
  @Published var job = ""
  @Published var progress = 0.0
  @Published var warning = ""
  @Published private var exportedRevision: UUID?
  var saved: Bool { exportedRevision == revision }
  @Published var scrubbing = false
  var busy: Bool { !job.isEmpty }
  var duration: Double { edits.duration }
  var canUndo: Bool { !history.isEmpty }
  var canRedo: Bool { !future.isEmpty }
  private var partialSelection: Bool { upper - lower > 0.01 && upper - lower < duration - 0.01 }
  var canKeep: Bool { partialSelection && upper - lower >= 0.1 }
  var canDelete: Bool { partialSelection && duration - (upper - lower) >= 0.1 }
  var totalMasks: Int { take.shields + edits.masks.count + edits.tracks.count }
  var notice: String {
    if !warning.isEmpty { return warning }
    if !reviewGaps.isEmpty { return tr("已保留完整时长，橙色横条标出的 \(reviewGaps.count) 段暂用全画面打码。", "Full duration kept. \(reviewGaps.count) ranges marked in orange are temporarily masked in full.") }
    return take.warnings.joined(separator: " ")
  }
  static func create(_ take: FilmTake) async throws -> StudioModel {
    let asset = AVURLAsset(url: take.workspace.source)
    guard let track = try await asset.loadTracks(withMediaType: .video).first else {
      throw ShotError.lost
    }
    let size = try await track.load(.naturalSize)
    let duration = try await track.load(.timeRange).duration.seconds
    guard duration.isFinite, duration > 0 else { throw FilmError(tr("录制时间过短。", "Recording too short.")) }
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
    var next = snapshot
    do {
      try next.edits.apply(lower, upper, keep: keep)
      next.lower = 0
      next.upper = next.edits.duration
      next.time = keep ? 0 : max(0, lower - 0.25)
      change(next)
    } catch { warning = error.localizedDescription }
  }
  func toggleSound(_ kind: SoundSource) {
    var next = snapshot
    if next.edits.enabled.contains(kind) {
      next.edits.enabled.remove(kind)
    } else {
      next.edits.enabled.insert(kind)
    }
    change(next)
  }
  func undo() {
    if let last = history.last { change(last, transition: .undo) }
  }
  func redo() {
    if let next = future.last { change(next, transition: .redo) }
  }
  func addMask(_ mask: FilmMask) {
    var next = snapshot
    if !mask.follows {
      next.edits.masks.append(mask)
      change(next)
    } else {
      guard time < 0.025 else {
        seek(0)
        warning = tr("请在首帧框选需要追踪的目标。", "Select the tracking target on the first frame.")
        return
      }
      next.time = 0
      change(next, follow: mask.rect)
    }
  }
  var nextGap: TrackingGap? {
    reviewGaps.first { $0.end > time } ?? reviewGaps.first
  }

  func reviewMix(for gap: TrackingGap) async throws -> FilmMix {
    guard reviewGaps.contains(where: { $0.id == gap.id && $0.source == gap.source })
    else { throw ShotError.lost }
    var preview = edits
    preview.enabled = []
    preview.spans = [gap.source]
    preview.tracks.remove(at: gap.track)
    return try await FilmMix.make(take, preview)
  }

  func repair(_ gap: TrackingGap, mask: FilmMask?, from offset: Double = 0) {
    guard !busy, reviewGaps.contains(where: { $0.id == gap.id && $0.source == gap.source })
    else { return }
    var next = snapshot
    next.time = gap.start
    if let mask, mask.follows {
      // If the target only reappears partway through a gap, leave the
      // unreviewed prefix covered. Never backfill it with an assumed position.
      var range = gap.source
      range.start += offset
      guard offset.isFinite, offset >= 0, filmTime(range.start) < filmTime(range.end) else {
        warning = tr("请向前移动一帧，再框选目标。", "Step back one frame and select the target.")
        return
      }
      next.time += offset
      let tail = TrackingGap(track: gap.track, source: range, start: next.time)
      change(next, follow: mask.rect, repair: tail)
      return
    }
    do {
      if let mask, !mask.valid { throw ShotError.render }
      let patch = ShieldPath(samples: [.init(time: gap.source.start, box: mask?.rect)])
      try next.edits.tracks[gap.track].repair(gap.source, with: patch)
      change(next)
    } catch { warning = error.localizedDescription }
  }

  private func change(
    _ proposed: Snapshot, transition: Transition = .edit, follow: CGRect? = nil,
    repair gap: TrackingGap? = nil
  ) {
    guard !busy else { return }
    pause()
    warning = ""
    progress = 0
    let previous = snapshot
    clearStrip()
    job = follow == nil ? tr("更新预览", "Updating preview") : tr("正在本机追踪", "Tracking locally")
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
            take.workspace.source, box: follow,
            spans: gap.map { [$0.source] } ?? proposed.edits.spans
          ) { [weak self] p in
            Task { @MainActor in self?.progress = p }
          }
          if let gap {
            try next.edits.tracks[gap.track].repair(gap.source, with: path)
          } else {
            try next.edits.addTrack(path)
          }
        }
        let newMix = try await FilmMix.make(take, next.edits)
        try Task.checkCancellation()
        // Only commit a history transition after the new preview is playable.
        switch transition {
        case .edit:
          next.revision = UUID()
          future.removeAll()
          history.append(previous)
          if history.count > 50 { history.removeFirst() }
        case .undo:
          history.removeLast()
          future.append(previous)
        case .redo:
          future.removeLast()
          history.append(previous)
        }
        revision = next.revision
        edits = next.edits
        reviewGaps = edits.reviewGaps
        mix = newMix
        player.replaceCurrentItem(with: newMix.playerItem())
        lower = next.lower
        upper = next.upper
        tool = .watch
        seek(next.time)
      } catch is CancellationError { warning = tr("操作已取消，保留之前的剪辑。", "Cancelled. Previous edit kept.") } catch {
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
      ShotBrand.name + " "
      + Date.now.formatted(.iso8601.year().month().day().time(includingFractionalSeconds: false))
      .replacingOccurrences(of: ":", with: "-") + ".mp4"
    panel.directoryURL = ExportSettings.directory
    guard panel.runModal() == .OK, let url = panel.url else { return }
    let temp = take.workspace.folder.appendingPathComponent(UUID().uuidString + ".mp4")
    progress = 0
    job = tr("正在导出 MP4", "Exporting MP4")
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
        exportedRevision = revision
      } catch is CancellationError { warning = tr("已取消导出。", "Export cancelled.") } catch {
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
                .frame(width: max(1, (width + 1) / CGFloat(count) - 1), height: 50)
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
          for gap in model.reviewGaps {
            context.fill(
              Path(
                CGRect(
                  x: gap.start * factor, y: size.height - 7,
                  width: max(3, gap.source.length * factor), height: 5)), with: .color(.orange))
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
          RoundedRectangle(cornerRadius: 4).fill(iris).frame(width: 13)
            .overlay(Capsule().fill(.white.opacity(0.85)).frame(width: 2, height: 14))
            .offset(x: x - 6.5)
        }
        Capsule().fill(.primary).frame(width: 2, height: 58)
          .overlay(Capsule().stroke(.background, lineWidth: 1))
          .overlay(alignment: .top) {
            Circle().fill(.primary).frame(width: 9, height: 9).offset(y: -3)
          }
          .offset(x: model.time * factor - 1, y: -4)
          .frame(height: 50, alignment: .top).allowsHitTesting(false)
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
    }.frame(height: 50).padding(.horizontal, 7).padding(.vertical, 6)
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(tr("时间轴", "Timeline"))
      .accessibilityValue(timeLabel(model.time, decimal: true))
      .accessibilityAdjustableAction { direction in
        model.seek(model.time + (direction == .increment ? 1 : -1) / Double(model.take.fps))
      }
  }
}
struct StudioView: View {
  @ObservedObject var model: StudioModel
  @State private var review: TrackingGap?
  @Environment(\.accessibilityReduceTransparency) private var solid
  var body: some View {
    ZStack {
      StudioMat()
      VStack(spacing: 0) {
        top
        Divider()
        ZStack {
          Color.clear
          PlayerPane(player: model.player)
            .aspectRatio(model.size, contentMode: .fit)
            .overlay { MaskDrawing(tool: model.tool, add: model.addMask) }
            .clipShape(Rectangle()).shadow(color: .black.opacity(0.14), radius: 12, y: 4)
            .padding(20)
        }
        Divider()
        VStack(spacing: 11) {
          transport
          Timeline(model: model)
          cuts
          HStack {
            if !model.notice.isEmpty {
              Label(model.notice, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange).lineLimit(2).help(model.notice)
            } else {
              Label(hint, systemImage: model.tool == .watch ? "info.circle" : model.tool.icon)
                .foregroundStyle(.secondary)
            }
            Spacer()
            if let gap = model.nextGap {
              Button {
                model.pause()
                review = gap
              } label: {
                Label(tr("查看原画并补码", "Review and repair"), systemImage: "viewfinder")
              }.help(tr("仅在复核窗口显示这一段的原始目标，其他打码仍然有效", "Show this target only in the review window. Other masks stay active."))
            }
            if model.saved {
              Label(tr("已导出", "Exported"), systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            }
          }.font(.callout).frame(minHeight: 18)
        }.padding(.horizontal, 26).padding(.vertical, 15).panelSurface()
      }.disabled(model.busy)
      if model.busy {
        Color(nsColor: .windowBackgroundColor).opacity(0.95)
        VStack(spacing: 16) {
          Text(model.job).font(.headline)
          ProgressView(value: model.progress).frame(width: 235)
          Button(tr("取消", "Cancel")) { model.cancel() }
        }.padding(26).shotGlass(20, solid: solid)
      }
    }.tint(irisInk)
      .sheet(item: $review) { gap in
        TrackingReview(model: model, gap: gap)
      }
  }
  private var top: some View {
    ZStack {
      HStack(spacing: 12) {
        VStack(alignment: .leading, spacing: 2) {
          Text(tr("录屏剪辑", "Video Editor")).font(.headline)
          Text("\(Int(model.size.width)) × \(Int(model.size.height))")
            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
        }
        Spacer()
        KeyButton(icon: "arrow.uturn.backward", title: tr("撤销剪辑  ⌘Z", "Undo edit  ⌘Z")) { model.undo() }
          .disabled(!model.canUndo).keyboardShortcut("z", modifiers: .command)
        KeyButton(icon: "arrow.uturn.forward", title: tr("重做剪辑  ⇧⌘Z", "Redo edit  ⇧⌘Z")) { model.redo() }
          .disabled(!model.canRedo).keyboardShortcut("z", modifiers: [.shift, .command])
        Button {
          model.export()
        } label: {
          Label(tr("导出 MP4", "Export MP4"), systemImage: "square.and.arrow.up")
            .fontWeight(.semibold).padding(.horizontal, 5)
        }.keyboardShortcut("s", modifiers: .command).controlSize(.large).mainAction()
      }.padding(.leading, 94).padding(.trailing, 22)
      ShieldPicker(
        selection: Binding(get: { model.tool }, set: { model.choose($0) }), includePlayback: true)
    }.frame(height: 62).panelSurface()
  }

  private var transport: some View {
    ZStack {
      HStack(spacing: 9) {
        Text(timeLabel(model.time, decimal: true)).fontWeight(.semibold)
        Text("/").foregroundStyle(.tertiary)
        Text(timeLabel(model.duration, decimal: true)).foregroundStyle(.secondary)
        if model.totalMasks > 0 {
          ShieldCount(count: model.totalMasks).padding(.leading, 6)
        }
        Spacer()
        ForEach(model.take.audio, id: \.kind) { track in
          audioControl(track.kind)
        }
        if model.take.audio.isEmpty {
          Label(tr("无音轨", "No audio"), systemImage: "speaker.slash").font(.callout).foregroundStyle(.secondary)
        }
      }.monospacedDigit()
      HStack(spacing: 6) {
        KeyButton(icon: "backward.frame", title: tr("向前一帧  ←", "Previous frame  ←")) {
          model.seek(model.time - 1 / Double(model.take.fps))
        }.keyboardShortcut(.leftArrow, modifiers: [])
        Button {
          model.play()
        } label: {
          Image(systemName: model.playing ? "pause.fill" : "play.fill")
            .font(.system(size: 14, weight: .bold)).offset(x: model.playing ? 0 : 1)
            .foregroundStyle(.white).frame(width: 32, height: 32)
            .background(iris, in: Circle())
        }.buttonStyle(PressFeedback()).keyboardShortcut(.space, modifiers: [])
          .accessibilityLabel(model.playing ? tr("暂停播放", "Pause") : tr("播放", "Play")).help(tr("播放或暂停  空格", "Play or pause  Space"))
        KeyButton(icon: "forward.frame", title: tr("向后一帧  →", "Next frame  →")) {
          model.seek(model.time + 1 / Double(model.take.fps))
        }.keyboardShortcut(.rightArrow, modifiers: [])
      }.padding(.horizontal, 7).padding(.vertical, 4).shotGlass(20)
    }
  }

  private func audioControl(_ kind: SoundSource) -> some View {
    let on = model.edits.enabled.contains(kind)
    return Button {
      model.toggleSound(kind)
    } label: {
      Label(
        kind.title,
        systemImage: on ? kind.symbol : kind == .system ? "speaker.slash.fill" : "mic.slash.fill"
      )
      .font(.callout.weight(.medium)).foregroundStyle(on ? irisInk : Color.secondary)
      .padding(.horizontal, 11).frame(height: 28)
      .background(on ? irisInk.opacity(0.10) : .primary.opacity(0.045), in: Capsule())
      .overlay(Capsule().strokeBorder(on ? irisInk.opacity(0.25) : .primary.opacity(0.10)))
    }.buttonStyle(PressFeedback()).help(on ? tr("点击移除", "Click to remove") + kind.title : tr("点击保留", "Click to keep") + kind.title)
      .accessibilityValue(on ? tr("开启", "On") : tr("已静音", "Muted"))
  }
  private var cuts: some View {
    HStack(spacing: 10) {
      Image(systemName: "selection.pin.in.out").foregroundStyle(irisInk)
      Text(timeLabel(model.lower, decimal: true) + " – " + timeLabel(model.upper, decimal: true))
        .monospacedDigit().font(.callout.weight(.medium))
      Divider().frame(height: 16)
      Button(tr("设为起点", "Set start")) { model.lower = min(model.time, max(0, model.upper - 0.04)) }
        .keyboardShortcut("i", modifiers: []).help(tr("设为起点  I", "Set start  I"))
      Button(tr("设为终点", "Set end")) {
        model.upper = max(model.time, min(model.duration, model.lower + 0.04))
      }.keyboardShortcut("o", modifiers: []).help(tr("设为终点  O", "Set end  O"))
      Button(tr("全选", "Select All")) {
        model.lower = 0
        model.upper = model.duration
      }
      Spacer()
      Button {
        model.cut(keep: true)
      } label: {
        Label(tr("保留选段", "Keep range"), systemImage: "crop")
      }.disabled(!model.canKeep).help(tr("选段需至少 0.1 秒", "Select at least 0.1 seconds"))
      Button {
        model.cut(keep: false)
      } label: {
        Label(tr("删除选段", "Delete range"), systemImage: "scissors")
      }.disabled(!model.canDelete).help(tr("删除后需至少保留 0.1 秒", "Keep at least 0.1 seconds after deletion"))
    }.tint(.primary)
  }
  var hint: String {
    switch model.tool {
    case .fixed: return tr("拖动框选敏感信息。固定打码会覆盖整条时间线。", "Drag over sensitive information. Fixed masks cover the full timeline.")
    case .follow: return tr("在首帧框选目标。暂时找不到时会继续搜索，并标出需要复核的片段。", "Select a target on the first frame. Tracking keeps searching and flags uncertain ranges for review.")
    case .watch:
      return model.edits.tracks.isEmpty
        ? tr("拖动两端选择片段，点击时间轴定位。关闭后清理临时录屏。", "Drag the ends to select a range. Click to seek. Closing removes temporary footage.") : tr("请逐段复核自动追踪效果，尤其是重叠、跳变和遮挡处。", "Review tracking carefully, especially around overlaps, cuts and obstructions.")
    }
  }
}
