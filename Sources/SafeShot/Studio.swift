import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

enum StudioInspectorTab: String, CaseIterable, Identifiable {
  case background
  case cursor
  case zoom
  case overlays
  case clip
  case audio

  var id: String { rawValue }

  var title: String {
    switch self {
    case .background: return tr("背景", "Background")
    case .cursor: return tr("光标", "Cursor")
    case .zoom: return tr("特写", "Zoom")
    case .overlays: return tr("叠加", "Overlays")
    case .clip: return tr("变速", "Speed")
    case .audio: return tr("音频", "Audio")
    }
  }

  var icon: String {
    switch self {
    case .background: return "photo.artframe"
    case .cursor: return "cursorarrow.motionlines"
    case .zoom: return "plus.magnifyingglass"
    case .overlays: return "square.stack.3d.up"
    case .clip: return "gauge.with.dots.needle.67percent"
    case .audio: return "waveform.and.mic"
    }
  }
}

@MainActor final class StudioModel: ObservableObject {
  let take: FilmTake
  let size: CGSize
  let title: String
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
  private var waveformJob: Task<Void, Never>?
  private var waveformEnvelopes: [SoundSource: AudioWaveformExtractor.SourceEnvelope]?
  private var isSeekInProgress = false
  private var pendingSeekTime: Double?
  private var toastJob: Task<Void, Never>?
  @Published private(set) var thumbnails = [CGImage]()
  @Published private(set) var waveform = [Float]()
  @Published private(set) var edits: FilmEdits
  @Published private(set) var outputSize: CGSize
  @Published private(set) var reviewGaps = [TrackingGap]()
  @Published var time = 0.0
  @Published var playing = false
  @Published var lower = 0.0
  @Published var upper = 0.0
  @Published var tool = ShieldTool.watch
  @Published var timelineZoom: Double = 1.0
  @Published var selectedZoomID: UUID?
  @Published var textInputFocused = false
  @Published var job = ""
  @Published private(set) var showModal = false
  @Published var progress = 0.0
  @Published var warning = ""
  @Published var statusToast = ""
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
  var selectedSegmentIndex: Int { edits.segmentIndex(at: time) ?? 0 }
  var canSplit: Bool {
    guard duration > 0.16, time > 0.08, time < duration - 0.08 else { return false }
    if let range = edits.segmentRange(at: selectedSegmentIndex) {
      return time > range.lowerBound + 0.05 && time < range.upperBound - 0.05
    }
    return false
  }
  var totalMasks: Int { take.shields + edits.masks.count + edits.tracks.count }
  var hasCursorEvents: Bool { !(take.events?.samples.isEmpty ?? true) }
  var hasClickEvents: Bool { !(take.events?.clicks.isEmpty ?? true) }
  var hasCamera: Bool { take.cameraURL != nil }
  var allKeystrokes: [KeystrokeEvent] { edits.resolvedKeystrokes(from: take.events) }
  var selectedZoom: ZoomSegment? { edits.zooms.first { $0.id == selectedZoomID } }
  var notice: String {
    if !warning.isEmpty { return warning }
    if !reviewGaps.isEmpty {
      return tr(
        "已保留完整时长，橙色横条标出的 \(reviewGaps.count) 段暂用全画面打码。",
        "Full duration kept. \(reviewGaps.count) ranges marked in orange are temporarily masked in full."
      )
    }
    return take.warnings.joined(separator: " ")
  }
  static func create(_ take: FilmTake, title: String? = nil) async throws -> StudioModel {
    let asset = AVURLAsset(url: take.workspace.source)
    guard let track = try await asset.loadTracks(withMediaType: .video).first else {
      throw ShotError.lost
    }
    let rawSize = try await track.load(.naturalSize)
    let transform = try await track.load(.preferredTransform)
    let oriented = CGRect(origin: .zero, size: rawSize).applying(transform)
    let size = CGSize(width: max(32, abs(oriented.width)), height: max(32, abs(oriented.height)))
    let duration = try await track.load(.timeRange).duration.seconds
    guard duration.isFinite, duration > 0 else {
      throw FilmError(tr("录制时间过短。", "Recording too short."))
    }
    let edits = FilmEdits(duration: duration, audio: Set(take.audio.map(\.kind)))
    let mix = try await FilmMix.make(take, edits)
    return StudioModel(
      take: take, size: size, title: title ?? tr("录屏剪辑", "Video Editor"), mix: mix, edits: edits)
  }
  private init(take: FilmTake, size: CGSize, title: String, mix: FilmMix, edits: FilmEdits) {
    self.take = take
    self.size = size
    self.title = title
    self.mix = mix
    self.edits = edits
    self.outputSize = mix.outputSize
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
    refreshWaveform()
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
  private func refreshWaveform() {
    waveformJob?.cancel()
    let tracks = take.audio
    let spans = edits.spans
    let enabled = edits.enabled
    guard !tracks.isEmpty, !enabled.isEmpty else {
      waveform = []
      return
    }
    if let envelopes = waveformEnvelopes {
      // Pure-memory projection (<0.05ms) instead of re-decoding AAC from disk!
      waveform = AudioWaveformExtractor.project(
        envelopes: envelopes, spans: spans, enabled: enabled, buckets: 140)
      return
    }
    waveformJob = Task { [weak self] in
      let envelopes = await Task.detached(priority: .utility) {
        await AudioWaveformExtractor.extractEnvelopes(from: tracks)
      }.value
      guard !Task.isCancelled, let self else { return }
      self.waveformEnvelopes = envelopes
      self.waveform = AudioWaveformExtractor.project(
        envelopes: envelopes, spans: self.edits.spans, enabled: self.edits.enabled, buckets: 140)
    }
  }
  private func showToast(_ text: String) {
    toastJob?.cancel()
    statusToast = text
    toastJob = Task { [weak self] in
      try? await Task.sleep(for: .seconds(2.4))
      guard !Task.isCancelled else { return }
      self?.statusToast = ""
    }
  }
  func close() {
    clearStrip()
    waveformJob?.cancel()
    waveformJob = nil
    toastJob?.cancel()
    toastJob = nil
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
  func seek(_ t: Double, exact: Bool = true) {
    if playing { pause() }
    let clamped = min(duration, max(0, t))
    time = clamped
    let target = filmTime(min(clamped, max(0, duration - 0.001)))
    if !exact {
      if isSeekInProgress {
        pendingSeekTime = clamped
        return
      }
      isSeekInProgress = true
      let tol = CMTime(seconds: 0.05, preferredTimescale: 600)
      player.seek(to: target, toleranceBefore: tol, toleranceAfter: tol) { [weak self] _ in
        Task { @MainActor in
          guard let self else { return }
          self.isSeekInProgress = false
          if let queued = self.pendingSeekTime {
            self.pendingSeekTime = nil
            self.seek(queued, exact: false)
          }
        }
      }
      return
    }
    pendingSeekTime = nil
    isSeekInProgress = false
    player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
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
  func splitAtPlayhead() {
    var next = snapshot
    do {
      _ = try next.edits.split(at: time)
      change(next)
      showToast(tr("已分割片段", "Clip split"))
    } catch { warning = error.localizedDescription }
  }
  func setSegmentSpeed(_ speed: Double, for index: Int) {
    var next = snapshot
    let wasFullRange = abs(lower) < 0.01 && abs(upper - duration) < 0.01
    do {
      try next.edits.setSpeed(speed, forSegment: index)
      if wasFullRange {
        next.lower = 0
        next.upper = next.edits.duration
      } else {
        next.lower = min(next.lower, max(0, next.edits.duration - 0.04))
        next.upper = min(next.upper, next.edits.duration)
      }
      next.time = min(next.time, next.edits.duration)
      change(next)
    } catch { warning = error.localizedDescription }
  }
  func deleteSegment(_ index: Int) {
    var next = snapshot
    do {
      let range = next.edits.segmentRange(at: index)
      try next.edits.deleteSegment(index)
      next.lower = 0
      next.upper = next.edits.duration
      next.time = min(next.edits.duration, max(0, (range?.lowerBound ?? 0) - 0.05))
      change(next)
    } catch { warning = error.localizedDescription }
  }
  func updateFrameStyle(_ mutate: (inout VideoFrameStyle) -> Void) {
    var next = snapshot
    mutate(&next.edits.frameStyle)
    guard next.edits.frameStyle != edits.frameStyle else { return }
    change(next)
  }
  func updateCursor(_ mutate: (inout CursorSettings) -> Void) {
    var next = snapshot
    mutate(&next.edits.cursor)
    guard next.edits.cursor != edits.cursor else { return }
    change(next)
  }
  func addZoom(at startTime: Double? = nil, scale: Double = 1.8) {
    guard duration >= 0.25 else { return }
    let t = startTime ?? time
    let segLen = min(1.8, max(0.5, duration * 0.25))
    let s = max(0, min(duration - 0.25, t))
    let e = min(duration, s + segLen)
    let mode: ZoomMode = hasCursorEvents ? .followCursor : .manual(x: 0.5, y: 0.5)
    let seg = ZoomSegment(start: s, end: e, scale: scale, mode: mode)
    var next = snapshot
    next.edits.addZoom(seg)
    selectedZoomID = seg.id
    next.time = min(duration, s + min(0.35, (e - s) * 0.5))
    change(next)
  }
  func autoGenerateZooms() {
    guard let events = take.events, !events.clicks.isEmpty else { return }
    let generated = SmartZoomEvaluator.autoGenerate(from: events, edits: edits)
    guard !generated.isEmpty else {
      showToast(tr("当前片段内未检测到点击事件", "No clicks found in current clips"))
      return
    }
    var next = snapshot
    next.edits.zooms = generated
    selectedZoomID = generated.first?.id
    change(next)
    showToast(tr("已自动生成 \(generated.count) 段特写", "Generated \(generated.count) smart zooms"))
  }
  func updateZoom(_ seg: ZoomSegment) {
    var next = snapshot
    next.edits.updateZoom(seg)
    guard next.edits.zooms != edits.zooms else { return }
    change(next)
  }
  func removeZoom(id: UUID) {
    var next = snapshot
    next.edits.removeZoom(id: id)
    if selectedZoomID == id { selectedZoomID = next.edits.zooms.first?.id }
    change(next)
  }
  func clearZooms() {
    guard !edits.zooms.isEmpty else { return }
    var next = snapshot
    next.edits.zooms = []
    selectedZoomID = nil
    change(next)
  }
  func setMotionBlur(_ value: Double) {
    let clamped = min(1.0, max(0.0, value))
    guard abs(clamped - edits.motionBlur) > 0.005 else { return }
    var next = snapshot
    next.edits.motionBlur = clamped
    change(next)
  }
  func updateCameraStyle(_ mutate: (inout CameraOverlaySettings) -> Void) {
    var next = snapshot
    mutate(&next.edits.cameraStyle)
    guard next.edits.cameraStyle != edits.cameraStyle else { return }
    change(next)
  }
  func updateKeystrokes(_ mutate: (inout KeystrokeSettings) -> Void) {
    var next = snapshot
    mutate(&next.edits.keystrokes)
    guard next.edits.keystrokes != edits.keystrokes else { return }
    change(next)
  }
  func addCustomKeystroke(label: String, duration segDur: Double = 1.4) {
    let cleaned = label.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !cleaned.isEmpty, duration >= 0.2 else { return }
    let s = max(0, min(duration - 0.2, time))
    let e = min(duration, s + max(0.3, segDur))
    var next = snapshot
    next.edits.customKeystrokes.append(KeystrokeEvent(t: s, endT: e, label: cleaned))
    next.edits.customKeystrokes.sort { $0.t < $1.t }
    next.edits.keystrokes.enabled = true
    change(next)
    showToast(tr("已添加按键提示 \(cleaned)", "Added keystroke \(cleaned)"))
  }
  func removeCustomKeystroke(id: UUID) {
    var next = snapshot
    next.edits.customKeystrokes.removeAll { $0.id == id }
    guard next.edits.customKeystrokes != edits.customKeystrokes else { return }
    change(next)
  }
  func setVolume(_ volume: Float, for kind: SoundSource) {
    var next = snapshot
    next.edits.volumes[kind] = max(0, min(2.0, volume))
    change(next)
  }
  func setMonoAudio(_ mono: Bool) {
    guard mono != edits.monoAudio else { return }
    var next = snapshot
    next.edits.monoAudio = mono
    change(next)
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
    preview.frameStyle = VideoFrameStyle()
    preview.zooms = []
    preview.cursor.enabled = false
    preview.cameraStyle.enabled = false
    preview.keystrokes.enabled = false
    preview.motionBlur = 0
    return try await FilmMix.make(take, preview)
  }

  func repair(_ gap: TrackingGap, mask: FilmMask?, from offset: Double = 0) {
    guard !busy, reviewGaps.contains(where: { $0.id == gap.id && $0.source == gap.source })
    else { return }
    var next = snapshot
    next.time = gap.start
    if let mask, mask.follows {
      var range = gap.source
      range.start += offset * max(0.25, gap.source.speed)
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
    let isBlocking = follow != nil
    if showModal { return }
    if busy {
      // Supersede an in-flight fast preview rebuild (e.g. ColorPicker drag) cleanly
      task?.cancel()
      task = nil
    }
    pause()
    warning = ""
    progress = 0
    let previous = snapshot
    let needsStripRefresh =
      proposed.edits.spans != edits.spans || proposed.edits.frameStyle != edits.frameStyle
      || proposed.edits.masks.count != edits.masks.count
      || proposed.edits.tracks.count != edits.tracks.count || follow != nil
    let needsWaveformRefresh =
      proposed.edits.spans != edits.spans || proposed.edits.enabled != edits.enabled
    let audioOnlyChange =
      follow == nil && gap == nil
      && proposed.edits.spans == edits.spans
      && proposed.edits.frameStyle == edits.frameStyle
      && proposed.edits.cursor == edits.cursor
      && proposed.edits.zooms == edits.zooms
      && proposed.edits.cameraStyle == edits.cameraStyle
      && proposed.edits.keystrokes == edits.keystrokes
      && proposed.edits.customKeystrokes == edits.customKeystrokes
      && abs(proposed.edits.motionBlur - edits.motionBlur) <= 0.005
      && proposed.edits.masks == edits.masks
      && proposed.edits.tracks.count == edits.tracks.count
      && (proposed.edits.enabled != edits.enabled
        || proposed.edits.volumes != edits.volumes
        || proposed.edits.monoAudio != edits.monoAudio)
    if needsStripRefresh && isBlocking { clearStrip() }
    showModal = isBlocking
    job = isBlocking ? tr("正在本机追踪", "Tracking locally") : tr("更新预览", "Updating preview")
    let runID = UUID()
    let currentTask = Task { [self] in
      defer {
        if self.activeJobID == runID {
          job = ""
          showModal = false
          task = nil
        }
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
        outputSize = newMix.outputSize
        reviewGaps = edits.reviewGaps
        mix = newMix
        if audioOnlyChange, player.currentItem != nil {
          // Live audioMix update avoids flushing the hardware video decoder pipeline.
          player.currentItem?.audioMix = newMix.mix
        } else {
          player.replaceCurrentItem(with: newMix.playerItem())
        }
        lower = next.lower
        upper = next.upper
        tool = .watch
        if !audioOnlyChange {
          seek(next.time)
        }
        if needsStripRefresh {
          previewJob?.cancel()
          refreshStrip()
        }
        if needsWaveformRefresh {
          refreshWaveform()
        }
      } catch is CancellationError {
        if isBlocking {
          warning = tr("操作已取消，保留之前的剪辑。", "Cancelled. Previous edit kept.")
        }
      } catch {
        warning = error.localizedDescription
      }
    }
    activeJobID = runID
    task = currentTask
  }
  private var activeJobID = UUID()
  func cancel() { task?.cancel() }

  private func defaultFilename(ext: String) -> String {
    ShotBrand.name + " "
      + Date.now.formatted(.iso8601.year().month().day().time(includingFractionalSeconds: false))
      .replacingOccurrences(of: ":", with: "-") + ".\(ext)"
  }

  func export(resolution: ExportResolution = .original) {
    guard !busy else { return }
    pause()
    let panel = NSSavePanel()
    panel.allowedContentTypes = [.mpeg4Movie]
    panel.nameFieldStringValue = defaultFilename(ext: "mp4")
    panel.directoryURL = ExportSettings.directory
    guard panel.runModal() == .OK, let url = panel.url else { return }
    let temp = take.workspace.folder.appendingPathComponent(UUID().uuidString + ".mp4")
    progress = 0
    showModal = true
    job = tr("正在导出 MP4", "Exporting MP4") + " (\(resolution.title))"
    warning = ""
    let runID = UUID()
    activeJobID = runID
    task = Task { [self] in
      defer {
        if self.activeJobID == runID {
          job = ""
          showModal = false
          task = nil
        }
        try? FileManager.default.removeItem(at: temp)
      }
      do {
        try await mix.export(to: temp, resolution: resolution) { [weak self] fraction in
          Task { @MainActor in self?.progress = fraction }
        }
        try Task.checkCancellation()
        try await Self.atomicSave(from: temp, to: url)
        exportedRevision = revision
        showToast(tr("已导出 MP4", "Exported MP4"))
      } catch is CancellationError {
        warning = tr("已取消导出。", "Export cancelled.")
      } catch {
        warning = error.localizedDescription
      }
    }
  }

  func exportGIF(preset: GIFPreset = .standard) {
    guard !busy else { return }
    pause()
    let panel = NSSavePanel()
    panel.allowedContentTypes = [.gif]
    panel.nameFieldStringValue = defaultFilename(ext: "gif")
    panel.directoryURL = ExportSettings.directory
    guard panel.runModal() == .OK, let url = panel.url else { return }
    let temp = take.workspace.folder.appendingPathComponent(UUID().uuidString + ".gif")
    progress = 0
    showModal = true
    job = tr("正在导出 GIF", "Exporting GIF") + " (\(preset.title))"
    warning = ""
    let runID = UUID()
    activeJobID = runID
    task = Task { [self] in
      defer {
        if self.activeJobID == runID {
          job = ""
          showModal = false
          task = nil
        }
        try? FileManager.default.removeItem(at: temp)
      }
      do {
        try await GIFExporter.export(mix: mix, preset: preset, to: temp) { [weak self] fraction in
          Task { @MainActor in self?.progress = fraction }
        }
        try Task.checkCancellation()
        try await Self.atomicSave(from: temp, to: url)
        exportedRevision = revision
        showToast(tr("已导出 GIF", "Exported GIF"))
      } catch is CancellationError {
        warning = tr("已取消导出。", "Export cancelled.")
      } catch {
        warning = error.localizedDescription
      }
    }
  }

  func copyToClipboard(asGIF: Bool, gifPreset: GIFPreset = .standard) {
    guard !busy else { return }
    pause()
    let ext = asGIF ? "gif" : "mp4"
    let temp = take.workspace.folder.appendingPathComponent(UUID().uuidString + ".\(ext)")
    progress = 0
    showModal = true
    job = asGIF ? tr("正在生成 GIF", "Encoding GIF") : tr("正在生成 MP4", "Encoding MP4")
    warning = ""
    let runID = UUID()
    activeJobID = runID
    task = Task { [self] in
      defer {
        if self.activeJobID == runID {
          job = ""
          showModal = false
          task = nil
        }
        try? FileManager.default.removeItem(at: temp)
      }
      do {
        if asGIF {
          try await GIFExporter.export(mix: mix, preset: gifPreset, to: temp) { [weak self] p in
            Task { @MainActor in self?.progress = p }
          }
        } else {
          try await mix.export(to: temp, resolution: .original) { [weak self] p in
            Task { @MainActor in self?.progress = p }
          }
        }
        try Task.checkCancellation()
        let staged = try QuickVideoPayload.stageDeliveryCopy(from: temp, isGIF: asGIF)
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.writeObjects([staged as NSURL])
        exportedRevision = revision
        showToast(asGIF ? tr("已复制 GIF 到剪贴板", "GIF copied to clipboard") : tr("已复制 MP4 到剪贴板", "MP4 copied to clipboard"))
      } catch is CancellationError {
        warning = tr("已取消。", "Cancelled.")
      } catch {
        warning = error.localizedDescription
      }
    }
  }

  private static func atomicSave(from temp: URL, to url: URL) async throws {
    try await Task.detached(priority: .utility) {
      let fm = FileManager.default
      let ext = url.pathExtension.isEmpty ? "mp4" : url.pathExtension
      let staged = url.deletingLastPathComponent().appendingPathComponent(
        ".safeshot-" + UUID().uuidString + "." + ext)
      defer { try? fm.removeItem(at: staged) }
      try fm.copyItem(at: temp, to: staged)
      if fm.fileExists(atPath: url.path) {
        _ = try fm.replaceItemAt(url, withItemAt: staged)
      } else {
        try fm.moveItem(at: staged, to: url)
      }
    }.value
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
  var onSelectZoom: () -> Void = {}
  @State private var dragging: Int?
  @State private var draggingZoomID: UUID?
  @State private var draggingZoomEdge: Int = 0 // 0 = body, 1 = start, 2 = end
  @State private var dragZoomDraft: ZoomSegment?

  private func rulerInterval(for width: CGFloat, duration: Double) -> Double {
    guard duration > 0 else { return 1 }
    let pxPerSec = Double(width) / duration
    let candidates: [Double] = [0.25, 0.5, 1, 2, 5, 10, 15, 30, 60, 120]
    return candidates.first { $0 * pxPerSec >= 56 } ?? 120
  }

  var body: some View {
    GeometryReader { outer in
      let viewportWidth = max(1, outer.size.width)
      let contentWidth = max(viewportWidth, viewportWidth * CGFloat(model.timelineZoom))
      if model.timelineZoom > 1.01 {
        ScrollViewReader { proxy in
          ScrollView(.horizontal, showsIndicators: true) {
            ZStack(alignment: .topLeading) {
              timelineTrack(width: contentWidth)
                .frame(width: contentWidth)
              Color.clear
                .frame(width: 2, height: 1)
                .id("playheadAnchor")
                .offset(x: min(contentWidth - 2, max(0, model.time / max(0.01, model.duration) * contentWidth)))
                .allowsHitTesting(false)
            }
            .padding(.bottom, 12)
          }
          .onChange(of: model.timelineZoom) { _, _ in
            proxy.scrollTo("playheadAnchor", anchor: .center)
          }
        }
      } else {
        timelineTrack(width: viewportWidth)
      }
    }.frame(height: model.timelineZoom > 1.01 ? 104 : 90).padding(.horizontal, 7).padding(.vertical, 4)
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(tr("时间轴", "Timeline"))
      .accessibilityValue(timeLabel(model.time, decimal: true))
      .accessibilityAdjustableAction { direction in
        model.seek(model.time + (direction == .increment ? 1 : -1) / Double(model.take.fps))
      }
  }

  @ViewBuilder
  private func timelineTrack(width: CGFloat) -> some View {
    let duration = max(0.01, model.duration)
    let factor = width / duration
    let a = model.lower * factor
    let b = model.upper * factor
    let step = rulerInterval(for: width, duration: duration)

    VStack(spacing: 2) {
      // Time Ruler
      Canvas { context, size in
        var t = 0.0
        while t <= duration + 0.001 {
          let x = CGFloat(t * factor)
          context.fill(
            Path(CGRect(x: x, y: size.height - 5, width: 1, height: 5)),
            with: .color(.secondary.opacity(0.45)))
          let label = timeLabel(t, decimal: step < 1)
          let text = Text(label).font(.system(size: 9, design: .monospaced)).foregroundColor(.secondary)
          context.draw(text, at: CGPoint(x: min(size.width - 18, max(16, x + 2)), y: 5))
          t += step
        }
      }
      .frame(width: width, height: 15)
      .allowsHitTesting(false)

      // Smart Zoom Track (click empty space to add zoom, drag segments or handles to edit)
      ZStack(alignment: .leading) {
        RoundedRectangle(cornerRadius: 5)
          .fill(.primary.opacity(0.045))
          .overlay(
            RoundedRectangle(cornerRadius: 5)
              .strokeBorder(.primary.opacity(0.08), lineWidth: 0.5)
          )
        if model.edits.zooms.isEmpty {
          HStack(spacing: 4) {
            Image(systemName: "plus.magnifyingglass").font(.system(size: 9))
            Text(tr("点击轨道添加特写镜头", "Click track to add smart zoom"))
              .font(.system(size: 10))
          }
          .foregroundStyle(.secondary.opacity(0.75))
          .frame(maxWidth: .infinity)
          .allowsHitTesting(false)
        }
        ForEach(model.edits.zooms) { rawSeg in
          let seg = (draggingZoomID == rawSeg.id ? dragZoomDraft : nil) ?? rawSeg
          let sx = seg.start * factor
          let sw = max(14, (seg.end - seg.start) * factor)
          let selected = model.selectedZoomID == seg.id
          RoundedRectangle(cornerRadius: 5)
            .fill(iris.opacity(selected ? 0.92 : 0.68))
            .overlay(
              RoundedRectangle(cornerRadius: 5)
                .strokeBorder(selected ? Color.white : .clear, lineWidth: 1.5)
            )
            .overlay {
              if sw >= 36 {
                Text(String(format: "%.1fx", seg.scale))
                  .font(.system(size: 9.5, weight: .bold, design: .rounded))
                  .foregroundStyle(.white)
                  .lineLimit(1)
              }
            }
            .frame(width: sw, height: 18)
            .gesture(
              DragGesture(minimumDistance: 0)
                .onChanged { value in
                  if draggingZoomID == nil {
                    draggingZoomID = rawSeg.id
                    dragZoomDraft = rawSeg
                    model.selectedZoomID = rawSeg.id
                    onSelectZoom()
                    let localX = value.startLocation.x
                    if localX <= 8 {
                      draggingZoomEdge = 1
                    } else if localX >= sw - 8 {
                      draggingZoomEdge = 2
                    } else {
                      draggingZoomEdge = 0
                    }
                  }
                  guard var draft = dragZoomDraft else { return }
                  let dt = value.translation.width / factor
                  if draggingZoomEdge == 1 {
                    draft.start = max(0, min(rawSeg.end - 0.25, rawSeg.start + dt))
                  } else if draggingZoomEdge == 2 {
                    draft.end = min(duration, max(rawSeg.start + 0.25, rawSeg.end + dt))
                  } else {
                    let len = rawSeg.end - rawSeg.start
                    let ns = max(0, min(duration - len, rawSeg.start + dt))
                    draft.start = ns
                    draft.end = ns + len
                  }
                  dragZoomDraft = draft
                }
                .onEnded { value in
                  if let draft = dragZoomDraft, abs(value.translation.width) > 2 {
                    model.updateZoom(draft)
                  } else {
                    model.seek(rawSeg.start + min(0.35, rawSeg.duration * 0.5))
                  }
                  draggingZoomID = nil
                  dragZoomDraft = nil
                }
            )
            .offset(x: sx)
        }
      }
      .frame(width: width, height: 20)
      .contentShape(Rectangle())
      .onTapGesture { loc in
        let t = min(duration, max(0, loc.x / factor))
        if let hit = model.edits.zooms.first(where: { t >= $0.start && t <= $0.end }) {
          model.selectedZoomID = hit.id
          model.seek(hit.start + min(0.35, hit.duration * 0.5))
          onSelectZoom()
        } else {
          model.addZoom(at: t)
          onSelectZoom()
        }
      }

      ZStack(alignment: .topLeading) {
        RoundedRectangle(cornerRadius: 9).fill(.primary.opacity(0.055))
        if !model.thumbnails.isEmpty {
          let count = model.thumbnails.count
          HStack(spacing: 1) {
            ForEach(0..<count, id: \.self) { index in
              Image(decorative: model.thumbnails[index], scale: 1)
                .resizable().scaledToFill()
                .frame(width: max(1, (width + 1) / CGFloat(count) - 1), height: 48)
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
          // Audio waveform overlay along bottom of strip with contrast scrim
          if !model.waveform.isEmpty {
            let scrimRect = CGRect(x: 0, y: size.height - 22, width: size.width, height: 22)
            context.fill(
              Path(scrimRect),
              with: .linearGradient(
                Gradient(colors: [.clear, .black.opacity(0.42)]),
                startPoint: CGPoint(x: 0, y: scrimRect.minY),
                endPoint: CGPoint(x: 0, y: scrimRect.maxY)))
            let count = model.waveform.count
            let barW = max(1.2, size.width / CGFloat(count))
            // Batch all 140 bars into just 2 paths instead of 280 individual draw calls!
            var bodyPath = Path()
            var capPath = Path()
            for (idx, peak) in model.waveform.enumerated() where peak > 0.02 {
              let h = max(2.5, CGFloat(peak) * 18)
              let x = CGFloat(idx) * barW
              let w = max(1, barW - 0.8)
              bodyPath.addRoundedRect(
                in: CGRect(x: x, y: size.height - h - 2, width: w, height: h),
                cornerSize: CGSize(width: 1, height: 1))
              capPath.addRoundedRect(
                in: CGRect(x: x, y: size.height - h - 2, width: w, height: min(h, 4)),
                cornerSize: CGSize(width: 1, height: 1))
            }
            context.fill(bodyPath, with: .color(iris.opacity(0.92)))
            context.fill(capPath, with: .color(.white.opacity(0.72)))
          }
          // Tracking gaps
          for gap in model.reviewGaps {
            context.fill(
              Path(
                CGRect(
                  x: gap.start * factor, y: size.height - 7,
                  width: max(3, gap.source.length * factor), height: 5)), with: .color(.orange))
          }
          // Segment cuts & active highlight (dual-stroke for light/dark legibility)
          var cursor = 0.0
          for (idx, span) in model.edits.spans.enumerated() {
            let segStart = cursor * factor
            let segW = span.length * factor
            if model.edits.spans.count > 1 && idx == model.selectedSegmentIndex {
              let box = CGRect(x: segStart + 1.5, y: 1.5, width: max(2, segW - 3), height: size.height - 3)
              context.stroke(
                Path(roundedRect: box, cornerRadius: 5),
                with: .color(.black.opacity(0.55)), lineWidth: 3)
              context.stroke(
                Path(roundedRect: box, cornerRadius: 5),
                with: .color(.white.opacity(0.95)), lineWidth: 1.5)
            }
            cursor += span.length
            if idx < model.edits.spans.count - 1 {
              context.fill(
                Path(CGRect(x: cursor * factor - 1, y: 0, width: 2, height: size.height)),
                with: .color(.orange))
            }
          }
        }
        .allowsHitTesting(false)

        // Speed pill badges on accelerated / slowed segments (only when segment is wide enough)
        ForEach(Array(model.edits.spans.enumerated()), id: \.offset) { idx, span in
          if abs(span.speed - 1.0) > 0.01, let range = model.edits.segmentRange(at: idx) {
            let segW = (range.upperBound - range.lowerBound) * factor
            if segW >= 34 {
              let segX = range.lowerBound * factor + 6
              let speedText = span.speed == floor(span.speed)
                ? "\(Int(span.speed))x" : String(format: "%.2gx", span.speed)
              Text(speedText)
                .font(.system(size: 10, weight: .bold, design: .rounded))
                .foregroundStyle(.white)
                .padding(.horizontal, 5).padding(.vertical, 1.5)
                .background(iris.opacity(0.92), in: Capsule())
                .offset(x: segX, y: 4)
                .allowsHitTesting(false)
            }
          }
        }

        ForEach(0..<2, id: \.self) { handleIdx in
          let x = handleIdx == 0 ? a : b
          RoundedRectangle(cornerRadius: 4).fill(iris).frame(width: 13)
            .overlay(Capsule().fill(.white.opacity(0.85)).frame(width: 2, height: 14))
            .offset(x: x - 6.5)
        }
        Capsule().fill(.primary).frame(width: 2, height: 56)
          .overlay(Capsule().stroke(.background, lineWidth: 1))
          .overlay(alignment: .top) {
            Circle().fill(.primary).frame(width: 9, height: 9).offset(y: -3)
          }
          .offset(x: model.time * factor - 1, y: -4)
          .frame(height: 48, alignment: .top).allowsHitTesting(false)
      }
      .frame(width: width, height: 48)
      .contentShape(Rectangle().inset(by: -6))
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
            model.seek(model.lower, exact: false)
          } else if dragging == 1 {
            model.upper = min(model.duration, max(time, model.lower + gap))
            model.seek(model.upper, exact: false)
          } else {
            model.seek(time, exact: false)
          }
        }.onEnded { _ in
          dragging = nil
          model.scrubbing = false
          model.seek(model.time, exact: true)
        })
    }
  }
}

private struct StudioInspectorPanel: View {
  @ObservedObject var model: StudioModel
  let tab: StudioInspectorTab
  @State private var bgMode = 0
  @State private var draftPadding = 0.08
  @State private var draftCorner = 0.035
  @State private var draftShadow = 0.42
  @State private var customColor = Color.indigo
  @State private var draftVolumes: [SoundSource: Double] = [:]
  @State private var draftCursorScale = 1.35
  @State private var draftCursorSmooth = 0.55
  @State private var draftClickRadius = 32.0
  @State private var draftZoomScale = 1.8
  @State private var draftMotionBlur = 0.35
  @State private var draftCameraScale = 0.22
  @State private var draftKeyScale = 1.0
  @State private var newKeyLabel = "⌘K"
  @FocusState private var keyFieldFocused: Bool
  @State private var isSyncing = false

  private let speedPresets: [Double] = [0.5, 1.0, 1.25, 1.5, 2.0, 4.0]
  private let zoomScalePresets: [Double] = [1.5, 1.8, 2.2, 2.8]

  private func syncFromModel() {
    isSyncing = true
    defer { DispatchQueue.main.async { isSyncing = false } }
    let style = model.edits.frameStyle
    draftPadding = style.padding
    draftCorner = style.cornerRadius
    draftShadow = style.shadow
    switch style.background {
    case .none: bgMode = 0
    case .gradient: bgMode = 1
    case .solid(let c):
      bgMode = 2
      customColor = c.swiftUIColor
    case .image: bgMode = 3
    }
    draftCursorScale = model.edits.cursor.scale
    draftCursorSmooth = model.edits.cursor.smoothing
    draftClickRadius = model.edits.cursor.clickRadius
    if let z = model.selectedZoom {
      draftZoomScale = z.scale
    }
    draftMotionBlur = model.edits.motionBlur
    draftCameraScale = model.edits.cameraStyle.scale
    draftKeyScale = model.edits.keystrokes.scale
    for track in model.take.audio {
      draftVolumes[track.kind] = Double(model.edits.volume(for: track.kind))
    }
  }

  var body: some View {
    ScrollView(.vertical, showsIndicators: false) {
      VStack(alignment: .leading, spacing: 14) {
        switch tab {
        case .background:
          backgroundSection
        case .cursor:
          cursorSection
        case .zoom:
          zoomSection
        case .overlays:
          overlaysSection
        case .clip:
          clipSpeedSection
        case .audio:
          audioMixerSection
        }
      }
      .padding(14)
    }
    .frame(width: 232)
    .panelSurface()
    .onAppear(perform: syncFromModel)
    .onChange(of: model.edits.frameStyle) { _, _ in syncFromModel() }
    .onChange(of: model.edits.volumes) { _, _ in syncFromModel() }
    .onChange(of: model.edits.cursor) { _, _ in syncFromModel() }
    .onChange(of: model.edits.zooms) { _, _ in syncFromModel() }
    .onChange(of: model.edits.cameraStyle) { _, _ in syncFromModel() }
    .onChange(of: model.edits.keystrokes) { _, _ in syncFromModel() }
    .onChange(of: model.edits.motionBlur) { _, _ in syncFromModel() }
    .onChange(of: model.selectedZoomID) { _, _ in syncFromModel() }
  }

  private var backgroundSection: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text(tr("背景画布", "Background Canvas")).font(.subheadline.weight(.semibold))
      Picker("", selection: $bgMode) {
        Text(tr("无", "None")).tag(0)
        Text(tr("渐变", "Gradient")).tag(1)
        Text(tr("纯色", "Solid")).tag(2)
        Text(tr("图片", "Image")).tag(3)
      }
      .pickerStyle(.segmented)
      .labelsHidden()
      .onChange(of: bgMode) { _, mode in
        guard !isSyncing else { return }
        switch mode {
        case 0:
          model.updateFrameStyle { $0.background = .none }
        case 1:
          if case .gradient = model.edits.frameStyle.background { break }
          model.updateFrameStyle { $0.background = .gradient(0) }
        case 2:
          if case .solid = model.edits.frameStyle.background { break }
          model.updateFrameStyle { $0.background = .solid(RGBAColor.solidPresets[0]) }
        case 3:
          if case .image = model.edits.frameStyle.background { break }
          pickBackgroundImage()
        default: break
        }
      }

      if bgMode == 1 {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 4), spacing: 6) {
          ForEach(GradientPreset.all) { preset in
            let selected = model.edits.frameStyle.background == .gradient(preset.id)
            Button {
              model.updateFrameStyle { $0.background = .gradient(preset.id) }
            } label: {
              RoundedRectangle(cornerRadius: 7)
                .fill(
                  LinearGradient(
                    colors: [preset.topLeft.swiftUIColor, preset.bottomRight.swiftUIColor],
                    startPoint: .topLeading, endPoint: .bottomTrailing)
                )
                .frame(height: 30)
                .overlay(
                  RoundedRectangle(cornerRadius: 7)
                    .strokeBorder(selected ? Color.white : .primary.opacity(0.14), lineWidth: selected ? 2 : 1)
                )
            }
            .buttonStyle(.plain)
            .help(preset.name)
          }
        }
      } else if bgMode == 2 {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 6), spacing: 6) {
          ForEach(Array(RGBAColor.solidPresets.enumerated()), id: \.offset) { _, color in
            let selected = model.edits.frameStyle.background == .solid(color)
            Button {
              model.updateFrameStyle { $0.background = .solid(color) }
            } label: {
              Circle()
                .fill(color.swiftUIColor)
                .frame(width: 24, height: 24)
                .overlay(
                  Circle().strokeBorder(selected ? irisInk : .primary.opacity(0.16), lineWidth: selected ? 2.5 : 1)
                )
            }
            .buttonStyle(.plain)
          }
        }
        ColorPicker(tr("自定义颜色", "Custom color"), selection: $customColor, supportsOpacity: false)
          .font(.caption)
          .onChange(of: customColor) { _, newColor in
            guard !isSyncing else { return }
            if let ns = NSColor(newColor).usingColorSpace(.sRGB) {
              let rgba = RGBAColor(
                r: Double(ns.redComponent), g: Double(ns.greenComponent), b: Double(ns.blueComponent))
              if case .solid(let existing) = model.edits.frameStyle.background,
                abs(existing.r - rgba.r) < 1e-3 && abs(existing.g - rgba.g) < 1e-3
                  && abs(existing.b - rgba.b) < 1e-3
              {
                return
              }
              model.updateFrameStyle { $0.background = .solid(rgba) }
            }
          }
      } else if bgMode == 3 {
        VStack(alignment: .leading, spacing: 6) {
          Button {
            pickBackgroundImage()
          } label: {
            Label(tr("选择背景图片…", "Choose Image…"), systemImage: "photo")
              .frame(maxWidth: .infinity)
          }
          if case .image(let url) = model.edits.frameStyle.background {
            Text(url.lastPathComponent)
              .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
          }
        }
      }

      Divider()
      Text(tr("输出比例", "Aspect Ratio")).font(.subheadline.weight(.semibold))
      LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 5), count: 2), spacing: 5) {
        ForEach(FrameAspect.allCases) { aspect in
          let selected = model.edits.frameStyle.aspect == aspect
          Button {
            model.updateFrameStyle { $0.aspect = aspect }
          } label: {
            Text(aspect.title)
              .font(.caption.weight(selected ? .semibold : .regular))
              .frame(maxWidth: .infinity).frame(height: 26)
              .background(selected ? irisInk.opacity(0.16) : .primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
              .overlay(
                RoundedRectangle(cornerRadius: 6)
                  .strokeBorder(selected ? irisInk.opacity(0.65) : .clear, lineWidth: 1)
              )
          }
          .buttonStyle(.plain)
        }
      }

      if model.edits.frameStyle.background != .none {
        Divider()
        Text(tr("画面样式", "Frame Style")).font(.subheadline.weight(.semibold))
        sliderRow(
          title: tr("边距", "Padding"),
          valueText: "\(Int((draftPadding * 100).rounded()))%",
          value: $draftPadding, range: 0.0...0.24
        ) {
          model.updateFrameStyle { $0.padding = draftPadding }
        }
        sliderRow(
          title: tr("圆角", "Corners"),
          valueText: "\(Int((draftCorner * 1000).rounded()))",
          value: $draftCorner, range: 0.0...0.08
        ) {
          model.updateFrameStyle { $0.cornerRadius = draftCorner }
        }
        sliderRow(
          title: tr("阴影", "Shadow"),
          valueText: "\(Int((draftShadow * 100).rounded()))%",
          value: $draftShadow, range: 0.0...1.0
        ) {
          model.updateFrameStyle { $0.shadow = draftShadow }
        }
      }
    }
  }

  private var cursorSection: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text(tr("光标与点击动效", "Cursor & Clicks")).font(.subheadline.weight(.semibold))
      if !model.hasCursorEvents {
        Text(
          tr(
            "此视频不含光标轨迹数据（外部导入或录制时关闭了光标）。你仍可在「特写」标签使用定点特写。",
            "No cursor metadata in this video (imported file or cursor disabled). Manual Smart Zoom is still available in the Zoom tab."
          )
        )
        .font(.caption).foregroundStyle(.secondary)
      } else {
        Toggle(
          tr("显示矢量光标", "Show Vector Cursor"),
          isOn: Binding(
            get: { model.edits.cursor.enabled },
            set: { val in model.updateCursor { $0.enabled = val } }
          )
        )
        .font(.caption)
        .toggleStyle(.switch)
        .controlSize(.small)

        if model.edits.cursor.enabled {
          Text(tr("光标样式", "Style")).font(.caption).foregroundStyle(.secondary)
          Picker(
            "",
            selection: Binding(
              get: { model.edits.cursor.style },
              set: { val in model.updateCursor { $0.style = val } }
            )
          ) {
            ForEach(CursorStyle.allCases) { style in
              Text(style.title).tag(style)
            }
          }
          .labelsHidden()
          .pickerStyle(.segmented)
          .controlSize(.small)

          sliderRow(
            title: tr("光标大小", "Size"),
            valueText: String(format: "%.2fx", draftCursorScale),
            value: $draftCursorScale, range: 0.8...2.8
          ) {
            model.updateCursor { $0.scale = draftCursorScale }
          }
          sliderRow(
            title: tr("轨迹平滑", "Smoothing"),
            valueText: "\(Int((draftCursorSmooth * 100).rounded()))%",
            value: $draftCursorSmooth, range: 0.0...1.0
          ) {
            model.updateCursor { $0.smoothing = draftCursorSmooth }
          }
          Toggle(
            tr("静止自动隐藏", "Auto-hide when idle"),
            isOn: Binding(
              get: { model.edits.cursor.autoHideIdle },
              set: { val in model.updateCursor { $0.autoHideIdle = val } }
            )
          )
          .font(.caption)
          .toggleStyle(.switch)
          .controlSize(.small)

          Divider()
          Toggle(
            tr("点击高亮波纹", "Click Ripple"),
            isOn: Binding(
              get: { model.edits.cursor.showClicks },
              set: { val in model.updateCursor { $0.showClicks = val } }
            )
          )
          .font(.caption)
          .toggleStyle(.switch)
          .controlSize(.small)

          if model.edits.cursor.showClicks {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 6), spacing: 6) {
              ForEach(Array(RGBAColor.solidPresets.dropFirst(4).prefix(6).enumerated()), id: \.offset) { _, color in
                let selected = model.edits.cursor.clickColor == color
                Button {
                  model.updateCursor { $0.clickColor = color }
                } label: {
                  Circle()
                    .fill(color.swiftUIColor)
                    .frame(width: 22, height: 22)
                    .overlay(
                      Circle().strokeBorder(selected ? irisInk : .primary.opacity(0.18), lineWidth: selected ? 2.5 : 1)
                    )
                    .overlay(
                      Circle().inset(by: 2.5).strokeBorder(selected ? Color.white : .clear, lineWidth: 1.5)
                    )
                }
                .buttonStyle(.plain)
              }
            }
            sliderRow(
              title: tr("波纹半径", "Ripple Radius"),
              valueText: "\(Int(draftClickRadius.rounded())) px",
              value: $draftClickRadius, range: 16...56
            ) {
              model.updateCursor { $0.clickRadius = draftClickRadius }
            }
          }
        }
      }
    }
  }

  private var zoomSection: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        Text(tr("智能特写镜头", "Smart Zoom")).font(.subheadline.weight(.semibold))
        Spacer()
        if !model.edits.zooms.isEmpty {
          Text("\(model.edits.zooms.count)")
            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
        }
      }

      HStack(spacing: 6) {
        Button {
          model.addZoom()
        } label: {
          Label(tr("添加特写", "Add Zoom"), systemImage: "plus.magnifyingglass")
            .font(.caption).frame(maxWidth: .infinity)
        }
        Button {
          model.autoGenerateZooms()
        } label: {
          Label(tr("自动生成", "Auto"), systemImage: "sparkles")
            .font(.caption).frame(maxWidth: .infinity)
        }
        .disabled(!model.hasClickEvents)
        .help(tr("根据录制时的鼠标点击自动生成特写段落", "Generate zoom segments from recorded clicks"))
      }

      if let seg = model.selectedZoom {
        Divider()
        HStack {
          Text(tr("当前特写", "Selected Zoom")).font(.caption.weight(.semibold))
          Spacer()
          Text(timeLabel(seg.start, decimal: true) + " – " + timeLabel(seg.end, decimal: true))
            .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
        }

        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 5), count: 4), spacing: 5) {
          ForEach(zoomScalePresets, id: \.self) { preset in
            let selected = abs(seg.scale - preset) < 0.05
            Button {
              var updated = seg
              updated.scale = preset
              draftZoomScale = preset
              model.updateZoom(updated)
            } label: {
              Text(String(format: "%.1fx", preset))
                .font(.caption.weight(selected ? .semibold : .regular).monospacedDigit())
                .frame(maxWidth: .infinity).frame(height: 24)
                .background(selected ? irisInk.opacity(0.16) : .primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
                .overlay(
                  RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(selected ? irisInk.opacity(0.65) : .clear, lineWidth: 1)
                )
            }
            .buttonStyle(.plain)
          }
        }

        sliderRow(
          title: tr("放大倍率", "Zoom Scale"),
          valueText: String(format: "%.2fx", draftZoomScale),
          value: $draftZoomScale, range: 1.25...3.5
        ) {
          var updated = seg
          updated.scale = draftZoomScale
          model.updateZoom(updated)
        }

        let isManual: Bool = {
          if case .manual = seg.mode { return true }
          return false
        }()
        Picker(
          "",
          selection: Binding<Int>(
            get: { isManual ? 1 : 0 },
            set: { val in
              var updated = seg
              updated.mode = val == 0 ? .followCursor : .manual(x: 0.5, y: 0.5)
              model.updateZoom(updated)
            }
          )
        ) {
          Text(tr("跟随光标", "Follow Cursor")).tag(0).disabled(!model.hasCursorEvents)
          Text(tr("定点特写", "Manual Target")).tag(1)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .controlSize(.small)

        if case .manual(let mx, let my) = seg.mode {
          Text(
            tr(
              "点击或拖动预览画面设定焦点 (\(Int(mx * 100))%, \(Int(my * 100))%)",
              "Click or drag preview to aim focus (\(Int(mx * 100))%, \(Int(my * 100))%)"
            )
          )
          .font(.caption2).foregroundStyle(.secondary)
        }

        Button(role: .destructive) {
          model.removeZoom(id: seg.id)
        } label: {
          Label(tr("删除此特写", "Remove Zoom"), systemImage: "trash")
            .font(.caption).frame(maxWidth: .infinity)
        }
      }

      if !model.edits.zooms.isEmpty {
        Divider()
        VStack(spacing: 4) {
          ForEach(Array(model.edits.zooms.enumerated()), id: \.element.id) { idx, seg in
            let selected = model.selectedZoomID == seg.id
            Button {
              model.selectedZoomID = seg.id
              model.seek(seg.start + min(0.35, seg.duration * 0.5))
            } label: {
              HStack {
                Text("#\(idx + 1)").font(.caption2.bold()).foregroundStyle(irisInk)
                Text(timeLabel(seg.start, decimal: true) + "–" + timeLabel(seg.end, decimal: true))
                  .font(.caption2.monospacedDigit())
                Spacer()
                Text(String(format: "%.1fx", seg.scale))
                  .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
              }
              .padding(.horizontal, 8).padding(.vertical, 5)
              .background(selected ? irisInk.opacity(0.14) : .primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 6))
            }
            .buttonStyle(.plain)
          }
        }
        Button(role: .destructive) {
          model.clearZooms()
        } label: {
          Text(tr("清除全部特写", "Clear All Zooms")).font(.caption).frame(maxWidth: .infinity)
        }
      }
    }
  }

  private var overlaysSection: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text(tr("动态模糊", "Motion Blur")).font(.subheadline.weight(.semibold))
      sliderRow(
        title: tr("镜头运动模糊", "Zoom Pan Blur"),
        valueText: "\(Int((draftMotionBlur * 100).rounded()))%",
        value: $draftMotionBlur, range: 0.0...1.0
      ) {
        model.setMotionBlur(draftMotionBlur)
      }
      Text(tr("仅在特写快速移动时生效，静止画面保持绝对锐利。", "Applies only during fast zoom pans; static text stays razor-sharp."))
        .font(.caption2).foregroundStyle(.secondary)

      Divider()
      Text(tr("摄像头画中画", "Webcam PiP")).font(.subheadline.weight(.semibold))
      if !model.hasCamera {
        Text(tr("录制前点击工具栏摄像头图标开启出镜，即可在成片中自由调整位置与形状。", "Enable the camera button before recording to customize presenter PiP here."))
          .font(.caption).foregroundStyle(.secondary)
      } else {
        Toggle(
          tr("显示摄像头", "Show Webcam"),
          isOn: Binding(
            get: { model.edits.cameraStyle.enabled },
            set: { val in model.updateCameraStyle { $0.enabled = val } }
          )
        )
        .font(.caption).toggleStyle(.switch).controlSize(.small)

        if model.edits.cameraStyle.enabled {
          Picker(
            "",
            selection: Binding(
              get: { model.edits.cameraStyle.shape },
              set: { val in model.updateCameraStyle { $0.shape = val } }
            )
          ) {
            ForEach(CameraShape.allCases) { shape in
              Text(shape.title).tag(shape)
            }
          }
          .labelsHidden().pickerStyle(.segmented).controlSize(.small)

          Picker(
            "",
            selection: Binding(
              get: { model.edits.cameraStyle.corner },
              set: { val in model.updateCameraStyle { $0.corner = val } }
            )
          ) {
            ForEach(CameraCorner.allCases) { corner in
              Text(corner.title).tag(corner)
            }
          }
          .labelsHidden().pickerStyle(.segmented).controlSize(.small)

          sliderRow(
            title: tr("画面大小", "Size"),
            valueText: "\(Int((draftCameraScale * 100).rounded()))%",
            value: $draftCameraScale, range: 0.12...0.38
          ) {
            model.updateCameraStyle { $0.scale = draftCameraScale }
          }

          Toggle(
            tr("水平镜像", "Mirror"),
            isOn: Binding(
              get: { model.edits.cameraStyle.mirror },
              set: { val in model.updateCameraStyle { $0.mirror = val } }
            )
          )
          .font(.caption).toggleStyle(.switch).controlSize(.small)

          Toggle(
            tr("特写时自动缩小", "Shrink during Zoom"),
            isOn: Binding(
              get: { model.edits.cameraStyle.shrinkDuringZoom },
              set: { val in model.updateCameraStyle { $0.shrinkDuringZoom = val } }
            )
          )
          .font(.caption).toggleStyle(.switch).controlSize(.small)
        }
      }

      Divider()
      Text(tr("按键提示 (HUD)", "Keystroke HUD")).font(.subheadline.weight(.semibold))
      Toggle(
        tr("显示按键提示", "Show Keystrokes"),
        isOn: Binding(
          get: { model.edits.keystrokes.enabled },
          set: { val in model.updateKeystrokes { $0.enabled = val } }
        )
      )
      .font(.caption).toggleStyle(.switch).controlSize(.small)

      if model.edits.keystrokes.enabled {
        Picker(
          "",
          selection: Binding(
            get: { model.edits.keystrokes.theme },
            set: { val in model.updateKeystrokes { $0.theme = val } }
          )
        ) {
          ForEach(KeystrokeTheme.allCases) { theme in
            Text(theme.title).tag(theme)
          }
        }
        .labelsHidden().pickerStyle(.segmented).controlSize(.small)

        Picker(
          "",
          selection: Binding(
            get: { model.edits.keystrokes.position },
            set: { val in model.updateKeystrokes { $0.position = val } }
          )
        ) {
          ForEach(KeystrokePosition.allCases) { pos in
            Text(pos.title).tag(pos)
          }
        }
        .labelsHidden().pickerStyle(.segmented).controlSize(.small)

        sliderRow(
          title: tr("胶囊大小", "Badge Scale"),
          valueText: String(format: "%.2fx", draftKeyScale),
          value: $draftKeyScale, range: 0.75...1.45
        ) {
          model.updateKeystrokes { $0.scale = draftKeyScale }
        }

        HStack(spacing: 5) {
          TextField("⌘K", text: $newKeyLabel)
            .textFieldStyle(.roundedBorder)
            .font(.caption)
            .focused($keyFieldFocused)
            .onSubmit {
              model.addCustomKeystroke(label: newKeyLabel)
              keyFieldFocused = false
            }
          Button(tr("添加", "Add")) {
            model.addCustomKeystroke(label: newKeyLabel)
            keyFieldFocused = false
          }
          .font(.caption)
          .disabled(newKeyLabel.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        .onChange(of: keyFieldFocused) { _, focused in
          model.textInputFocused = focused
        }
        .onDisappear { model.textInputFocused = false }

        let recordedCount = model.take.events?.keystrokes.count ?? 0
        if recordedCount > 0 {
          Text(tr("已自动录制 \(recordedCount) 个快捷键提示", "\(recordedCount) recorded shortcuts active"))
            .font(.caption2).foregroundStyle(.secondary)
        }

        if !model.edits.customKeystrokes.isEmpty {
          VStack(spacing: 4) {
            ForEach(model.edits.customKeystrokes) { ev in
              HStack(spacing: 6) {
                Button {
                  model.seek(ev.t + min(0.25, max(0, (ev.endT - ev.t) * 0.5)))
                } label: {
                  HStack(spacing: 6) {
                    Text(ev.label).font(.caption.bold())
                    Text(timeLabel(ev.t, decimal: true))
                      .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                    Spacer()
                  }
                  .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                Button {
                  model.removeCustomKeystroke(id: ev.id)
                } label: {
                  Image(systemName: "xmark.circle.fill").font(.caption).foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
              }
              .padding(.horizontal, 8).padding(.vertical, 4)
              .background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 6))
            }
          }
        }
      }
    }
  }

  private var clipSpeedSection: some View {
    let segIdx = model.selectedSegmentIndex
    let currentSpeed = model.edits.spans.indices.contains(segIdx) ? model.edits.spans[segIdx].speed : 1.0
    return VStack(alignment: .leading, spacing: 12) {
      HStack {
        Text(tr("片段变速", "Clip Speed")).font(.subheadline.weight(.semibold))
        Spacer()
        Text(tr("片段 \(segIdx + 1)/\(model.edits.spans.count)", "Clip \(segIdx + 1)/\(model.edits.spans.count)"))
          .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
      }
      LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 5), count: 3), spacing: 5) {
        ForEach(speedPresets, id: \.self) { speed in
          let selected = abs(currentSpeed - speed) < 0.01
          let label = speed == floor(speed) ? "\(Int(speed))x" : String(format: "%.2gx", speed)
          Button {
            model.setSegmentSpeed(speed, for: segIdx)
          } label: {
            Text(label)
              .font(.caption.weight(selected ? .semibold : .regular).monospacedDigit())
              .frame(maxWidth: .infinity).frame(height: 26)
              .background(selected ? irisInk.opacity(0.16) : .primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
              .overlay(
                RoundedRectangle(cornerRadius: 6)
                  .strokeBorder(selected ? irisInk.opacity(0.65) : .clear, lineWidth: 1)
              )
          }
          .buttonStyle(.plain)
        }
      }
      HStack(spacing: 6) {
        Button {
          model.splitAtPlayhead()
        } label: {
          Label(tr("分割", "Split"), systemImage: "square.split.2x1")
            .font(.caption).frame(maxWidth: .infinity)
        }
        .disabled(!model.canSplit)
        Button(role: .destructive) {
          model.deleteSegment(segIdx)
        } label: {
          Label(tr("删段", "Delete"), systemImage: "trash")
            .font(.caption).frame(maxWidth: .infinity)
        }
        .disabled(model.edits.spans.count <= 1)
      }
      Text(tr("在时间轴按 ⌘B 分割片段后，可为每一段单独设置播放倍速或删除。", "Press ⌘B to split the timeline, then adjust speed or delete individual clips."))
        .font(.caption).foregroundStyle(.secondary)
    }
  }

  private var audioMixerSection: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text(tr("音轨混音", "Audio Mixer")).font(.subheadline.weight(.semibold))
      if model.take.audio.isEmpty {
        Text(tr("当前视频没有音轨。", "This video has no audio tracks."))
          .font(.caption).foregroundStyle(.secondary)
      } else {
        ForEach(model.take.audio, id: \.kind) { track in
          let enabled = model.edits.enabled.contains(track.kind)
          let volBinding = Binding<Double>(
            get: { draftVolumes[track.kind] ?? Double(model.edits.volume(for: track.kind)) },
            set: { draftVolumes[track.kind] = $0 }
          )
          VStack(alignment: .leading, spacing: 4) {
            HStack {
              Button {
                model.toggleSound(track.kind)
              } label: {
                Image(systemName: enabled ? track.kind.symbol : "speaker.slash.fill")
                  .foregroundStyle(enabled ? irisInk : .secondary)
              }
              .buttonStyle(.plain)
              Text(track.kind.title).font(.caption.weight(.medium))
              Spacer()
              Text("\(Int((volBinding.wrappedValue * 100).rounded()))%")
                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            Slider(value: volBinding, in: 0.0...2.0) { editing in
              if !editing {
                model.setVolume(Float(volBinding.wrappedValue), for: track.kind)
              }
            }
            .disabled(!enabled)
          }
        }
        Toggle(
          tr("单声道混合 (Mono)", "Mix to Mono"),
          isOn: Binding(
            get: { model.edits.monoAudio },
            set: { model.setMonoAudio($0) }
          )
        )
        .font(.caption)
        .toggleStyle(.switch)
        .controlSize(.small)
      }
    }
  }

  private func sliderRow(
    title: String, valueText: String, value: Binding<Double>, range: ClosedRange<Double>,
    onCommit: @escaping () -> Void
  ) -> some View {
    VStack(alignment: .leading, spacing: 2) {
      HStack {
        Text(title).font(.caption).foregroundStyle(.secondary)
        Spacer()
        Text(valueText).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
      }
      Slider(value: value, in: range) { editing in
        if !editing { onCommit() }
      }
      .controlSize(.small)
    }
  }

  private func pickBackgroundImage() {
    let panel = NSOpenPanel()
    panel.allowedContentTypes = [.png, .jpeg, .tiff, .heic]
    panel.allowsMultipleSelection = false
    if panel.runModal() == .OK, let url = panel.url {
      let ext = url.pathExtension.isEmpty ? "png" : url.pathExtension
      let staged = model.take.workspace.folder.appendingPathComponent("bg-\(UUID().uuidString).\(ext)")
      let finalURL: URL
      if (try? FileManager.default.copyItem(at: url, to: staged)) != nil {
        finalURL = staged
      } else {
        finalURL = url
      }
      model.updateFrameStyle { $0.background = .image(finalURL) }
    } else {
      syncFromModel()
    }
  }
}

struct StudioView: View {
  @ObservedObject var model: StudioModel
  @State private var review: TrackingGap?
  @State private var activeTab: StudioInspectorTab = .background
  @State private var inspectorOpen = false
  @State private var initializedInspector = false
  @State private var userToggledInspector = false
  @State private var draftManualTarget: CGPoint?
  @Environment(\.accessibilityReduceTransparency) private var solid

  var body: some View {
    ZStack {
      StudioMat()
      VStack(spacing: 0) {
        top
        Divider()
        GeometryReader { stageGeo in
          HStack(spacing: 0) {
            inspectorRail
            if inspectorOpen {
              Divider()
              StudioInspectorPanel(model: model, tab: activeTab)
                .transition(.move(edge: .leading).combined(with: .opacity))
            }
            Divider()
            ZStack {
              Color.clear
              let normRect = model.edits.frameStyle.normalizedContentRect(for: model.size)
              PlayerPane(player: model.player)
                .aspectRatio(model.outputSize, contentMode: .fit)
                .overlay {
                  GeometryReader { frameGeo in
                    let contentW = frameGeo.size.width * normRect.width
                    let contentH = frameGeo.size.height * normRect.height
                    let offsetX = frameGeo.size.width * normRect.minX
                    let offsetY = frameGeo.size.height * normRect.minY
                    ZStack(alignment: .topLeading) {
                      MaskDrawing(tool: model.tool, add: model.addMask)
                      if inspectorOpen && model.tool == .watch && activeTab == .zoom,
                        let seg = model.selectedZoom,
                        case .manual(let mx, let my) = seg.mode
                      {
                        let viewport = SmartZoomEvaluator(
                          segments: model.edits.zooms, edits: model.edits, trajectory: nil
                        ).currentViewport(at: model.time)
                        let srcX = draftManualTarget?.x ?? CGFloat(mx)
                        let srcY = draftManualTarget?.y ?? CGFloat(my)
                        let viewX = min(1, max(0, (srcX - viewport.minX) / max(0.01, viewport.width)))
                        let viewY = min(1, max(0, (srcY - viewport.minY) / max(0.01, viewport.height)))
                        Color.clear
                          .contentShape(Rectangle())
                          .overlay(alignment: .topLeading) {
                            ZStack {
                              Circle().stroke(.black.opacity(0.6), lineWidth: 3).frame(width: 24, height: 24)
                              Circle().stroke(.white, lineWidth: 1.5).frame(width: 24, height: 24)
                              Circle().fill(iris).frame(width: 6, height: 6)
                            }
                            .offset(
                              x: max(0, min(contentW, contentW * viewX)) - 12,
                              y: max(0, min(contentH, contentH * viewY)) - 12
                            )
                            .allowsHitTesting(false)
                          }
                          .gesture(
                            DragGesture(minimumDistance: 0)
                              .onChanged { value in
                                let vx = min(1, max(0, value.location.x / max(1, contentW)))
                                let vy = min(1, max(0, value.location.y / max(1, contentH)))
                                let nx = min(1, max(0, viewport.minX + vx * viewport.width))
                                let ny = min(1, max(0, viewport.minY + vy * viewport.height))
                                draftManualTarget = CGPoint(x: nx, y: ny)
                              }
                              .onEnded { value in
                                let vx = min(1, max(0, value.location.x / max(1, contentW)))
                                let vy = min(1, max(0, value.location.y / max(1, contentH)))
                                let nx = min(1, max(0, viewport.minX + vx * viewport.width))
                                let ny = min(1, max(0, viewport.minY + vy * viewport.height))
                                draftManualTarget = nil
                                var updated = seg
                                updated.mode = .manual(x: Double(nx), y: Double(ny))
                                model.updateZoom(updated)
                              }
                          )
                      }
                    }
                    .frame(width: contentW, height: contentH)
                    .offset(x: offsetX, y: offsetY)
                  }
                }
                .clipShape(Rectangle()).shadow(color: .black.opacity(0.14), radius: 12, y: 4)
                .padding(20)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
          }
          .onAppear {
            if !initializedInspector {
              initializedInspector = true
              inspectorOpen = stageGeo.size.width >= 940
            }
          }
          .onChange(of: stageGeo.size.width) { _, width in
            if !userToggledInspector {
              inspectorOpen = width >= 940
            }
          }
        }
        Divider()
        VStack(spacing: 8) {
          transport
          Timeline(model: model) {
            activeTab = .zoom
            inspectorOpen = true
            userToggledInspector = true
          }
          cuts
          HStack {
            if !model.notice.isEmpty {
              Label(model.notice, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange).lineLimit(2).help(model.notice)
            } else if !model.statusToast.isEmpty {
              Label(model.statusToast, systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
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
              }.help(
                tr(
                  "仅在复核窗口显示这一段的原始目标，其他打码仍然有效",
                  "Show this target only in the review window. Other masks stay active."))
            }
            if model.saved {
              Label(tr("已导出", "Exported"), systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            }
          }.font(.callout).frame(minHeight: 18)
        }.padding(.horizontal, 24).padding(.vertical, 12).panelSurface()
      }.disabled(model.showModal)
      if model.showModal {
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

  private var inspectorRail: some View {
    VStack(spacing: 6) {
      ForEach(StudioInspectorTab.allCases) { tab in
        let active = inspectorOpen && activeTab == tab
        Button {
          userToggledInspector = true
          withAnimation(.easeInOut(duration: 0.16)) {
            if activeTab == tab {
              inspectorOpen.toggle()
            } else {
              activeTab = tab
              inspectorOpen = true
            }
          }
        } label: {
          VStack(spacing: 3) {
            Image(systemName: tab.icon).font(.system(size: 14, weight: .medium))
            Text(tab.title)
              .font(.system(size: 9.5, weight: .medium))
              .lineLimit(1)
              .minimumScaleFactor(0.72)
              .padding(.horizontal, 2)
          }
          .foregroundStyle(active ? irisInk : .secondary)
          .frame(width: 44, height: 42)
          .background(active ? irisInk.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .help(tab.title)
      }
      Spacer()
    }
    .padding(.vertical, 10)
    .frame(width: 50)
    .panelSurface()
  }

  private var top: some View {
    ZStack {
      HStack(spacing: 12) {
        VStack(alignment: .leading, spacing: 2) {
          Text(model.title).font(.headline).lineLimit(1).truncationMode(.middle)
          Text("\(Int(model.outputSize.width)) × \(Int(model.outputSize.height))")
            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
        }.frame(maxWidth: 200, alignment: .leading)
        Spacer()
        KeyButton(icon: "arrow.uturn.backward", title: tr("撤销剪辑  ⌘Z", "Undo edit  ⌘Z")) { model.undo() }
          .disabled(!model.canUndo).keyboardShortcut("z", modifiers: .command)
        KeyButton(icon: "arrow.uturn.forward", title: tr("重做剪辑  ⇧⌘Z", "Redo edit  ⇧⌘Z")) { model.redo() }
          .disabled(!model.canRedo).keyboardShortcut("z", modifiers: [.shift, .command])
        HStack(spacing: 4) {
          Button {
            model.export(resolution: .original)
          } label: {
            Label(tr("导出 MP4", "Export MP4"), systemImage: "square.and.arrow.up")
              .fontWeight(.semibold).padding(.horizontal, 5)
          }
          .keyboardShortcut("s", modifiers: .command)
          .controlSize(.large)
          .mainAction()

          Menu {
            Section(tr("导出 MP4", "Export MP4")) {
              ForEach(ExportResolution.allCases) { res in
                Button(tr("MP4 · ", "MP4 · ") + res.title) { model.export(resolution: res) }
              }
            }
            Section(tr("导出 GIF", "Export GIF")) {
              ForEach(GIFPreset.allCases, id: \.self) { preset in
                Button("GIF · \(preset.title)") { model.exportGIF(preset: preset) }
              }
            }
            Divider()
            Button(tr("复制 MP4 到剪贴板", "Copy MP4 to Clipboard")) { model.copyToClipboard(asGIF: false) }
            Button(tr("复制 GIF 到剪贴板", "Copy GIF to Clipboard")) { model.copyToClipboard(asGIF: true) }
          } label: {
            Image(systemName: "chevron.down")
              .font(.system(size: 11, weight: .semibold))
              .frame(width: 24, height: 28)
          }
          .menuStyle(.borderlessButton)
          .menuIndicator(.hidden)
          .frame(width: 26, height: 32)
          .background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
          .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.primary.opacity(0.10)))
          .help(tr("更多导出格式与剪贴板复制", "More export formats & copy to clipboard"))
        }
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
          guard !model.textInputFocused else { return }
          model.seek(model.time - 1 / Double(model.take.fps))
        }.keyboardShortcut(.leftArrow, modifiers: [])
        Button {
          guard !model.textInputFocused else { return }
          model.play()
        } label: {
          Image(systemName: model.playing ? "pause.fill" : "play.fill")
            .font(.system(size: 14, weight: .bold)).offset(x: model.playing ? 0 : 1)
            .foregroundStyle(.white).frame(width: 32, height: 32)
            .background(iris, in: Circle())
        }.buttonStyle(PressFeedback()).keyboardShortcut(.space, modifiers: [])
          .accessibilityLabel(model.playing ? tr("暂停播放", "Pause") : tr("播放", "Play"))
          .help(tr("播放或暂停  空格", "Play or pause  Space"))
        KeyButton(icon: "forward.frame", title: tr("向后一帧  →", "Next frame  →")) {
          guard !model.textInputFocused else { return }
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
    HStack(spacing: 8) {
      Image(systemName: "selection.pin.in.out").foregroundStyle(irisInk)
      Text(timeLabel(model.lower, decimal: true) + " – " + timeLabel(model.upper, decimal: true))
        .monospacedDigit().font(.callout.weight(.medium))
      Divider().frame(height: 16)
      Button(tr("起点", "In")) {
        guard !model.textInputFocused else { return }
        model.lower = min(model.time, max(0, model.upper - 0.04))
      }
        .keyboardShortcut("i", modifiers: []).help(tr("设为起点  I", "Set start  I"))
      Button(tr("终点", "Out")) {
        guard !model.textInputFocused else { return }
        model.upper = max(model.time, min(model.duration, model.lower + 0.04))
      }.keyboardShortcut("o", modifiers: []).help(tr("设为终点  O", "Set end  O"))
      Button(tr("全选", "All")) {
        model.lower = 0
        model.upper = model.duration
      }
      Button {
        model.splitAtPlayhead()
      } label: {
        Label(tr("分割", "Split"), systemImage: "square.split.2x1")
      }
      .disabled(!model.canSplit)
      .keyboardShortcut("b", modifiers: .command)
      .help(tr("在播放头处分割片段  ⌘B", "Split clip at playhead  ⌘B"))

      Spacer(minLength: 4)

      HStack(spacing: 4) {
        Image(systemName: "minus.magnifyingglass").font(.caption2).foregroundStyle(.secondary)
        Slider(value: $model.timelineZoom, in: 1.0...6.0)
          .frame(width: 68)
          .controlSize(.mini)
          .help(tr("缩放时间轴", "Zoom timeline"))
        Image(systemName: "plus.magnifyingglass").font(.caption2).foregroundStyle(.secondary)
      }

      Divider().frame(height: 16)

      Button {
        model.cut(keep: true)
      } label: {
        Label(tr("保留选段", "Keep"), systemImage: "crop")
      }.disabled(!model.canKeep).help(tr("选段需至少 0.1 秒", "Select at least 0.1 seconds"))
      Button {
        model.cut(keep: false)
      } label: {
        Label(tr("删除选段", "Cut"), systemImage: "scissors")
      }.disabled(!model.canDelete).help(tr("删除后需至少保留 0.1 秒", "Keep at least 0.1 seconds after deletion"))
    }.tint(.primary)
  }

  var hint: String {
    switch model.tool {
    case .fixed:
      return tr("拖动框选敏感信息。固定打码会覆盖整条时间线。", "Drag over sensitive information. Fixed masks cover the full timeline.")
    case .follow:
      return tr("在首帧框选目标。暂时找不到时会继续搜索，并标出需要复核的片段。", "Select a target on the first frame. Tracking keeps searching and flags uncertain ranges for review.")
    case .watch:
      return model.edits.tracks.isEmpty
        ? tr("拖动两端裁剪，⌘B 分割，点击特写轨道加镜头，左侧可调背景、光标与变速。", "Drag ends to trim, ⌘B to split, click zoom track to add zooms, use the left rail for canvas & cursor.")
        : tr("请逐段复核自动追踪效果，尤其是重叠、跳变和遮挡处。", "Review tracking carefully, especially around overlaps, cuts and obstructions.")
    }
  }
}
