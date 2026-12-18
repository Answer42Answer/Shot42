import AVFoundation
import CoreImage
import Foundation

struct ShieldPath {
  struct Sample {
    let time: Double
    let box: CGRect
  }
  var samples: [Sample] = []
  var lostAt: Double?
  func at(_ t: Double) -> CGRect {
    guard !samples.isEmpty, t.isFinite, t >= 0 else { return FilmMask.unit }
    if let lostAt, t >= lostAt - 0.001 { return FilmMask.unit }
    var lo = 0
    var hi = samples.count
    while lo < hi {
      let m = (lo + hi) / 2
      if samples[m].time <= t { lo = m + 1 } else { hi = m }
    }
    // Cover both neighbouring decoded observations at frame-rate conversions.
    return samples[max(0, lo - 1)].box.union(samples[min(samples.count - 1, lo)].box)
      .intersection(FilmMask.unit)
  }

  static func analyze(
    _ url: URL, box: CGRect, from start: Double = 0, progress: @escaping (Double) -> Void
  ) async throws -> ShieldPath {
    let asset = AVURLAsset(url: url)
    let duration = try await asset.load(.duration).seconds
    guard let track = try await asset.loadTracks(withMediaType: .video).first else {
      throw ShotError.lost
    }
    let reader = try AVAssetReader(asset: asset)
    if start > 0 { reader.timeRange = CMTimeRange(start: filmTime(start), end: filmTime(duration)) }
    let output = AVAssetReaderTrackOutput(
      track: track,
      outputSettings: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
      ])
    output.alwaysCopiesSampleData = false
    guard reader.canAdd(output) else { throw FilmError("此视频无法读取。") }
    reader.add(output)
    guard reader.startReading() else { throw reader.error ?? ShotError.lost }
    defer { if reader.status == .reading { reader.cancelReading() } }
    var result = ShieldPath()
    var tracker: FilmTracker?
    let context = CIContext(options: [.cacheIntermediates: false])
    while let sample = output.copyNextSampleBuffer() {
      try Task.checkCancellation()
      guard let buffer = sample.imageBuffer else { throw ShotError.lost }
      let time = sample.presentationTimeStamp.seconds
      let target: CGRect? = try autoreleasepool {
        if let tracker { return tracker.next(buffer) }
        let ci = CIImage(cvPixelBuffer: buffer)
        guard let first = context.createCGImage(ci, from: ci.extent) else { throw ShotError.render }
        tracker = try FilmTracker(box: box, referenceImage: first, context: context)
        return box
      }
      guard let target else {
        result.lostAt = time
        return result
      }
      result.samples.append(.init(time: time, box: target))
      if result.samples.count % 6 == 0 {
        progress(min(1, max(0, (time - start) / max(0.001, duration - start))))
      }
    }
    guard reader.status == .completed, !result.samples.isEmpty else {
      throw reader.error ?? ShotError.lost
    }
    return result
  }
}

struct FilmEdits {
  struct Span: Equatable {
    var start: Double
    var end: Double
    var length: Double { end - start }
  }
  var spans: [Span]
  var enabled: Set<SoundSource>
  var masks: [FilmMask] = []
  var tracks: [ShieldPath] = []
  var duration: Double { spans.reduce(0) { $0 + $1.length } }
  init(duration: Double, audio: Set<SoundSource>) {
    spans = [Span(start: 0, end: duration)]
    enabled = audio
  }
  func slice(from: Double, to: Double) -> [Span] {
    var cursor = 0.0
    var out = [Span]()
    for segment in spans {
      let a = max(from - cursor, 0)
      let b = min(to - cursor, segment.length)
      if b - a > 0.0001 { out.append(Span(start: segment.start + a, end: segment.start + b)) }
      cursor += segment.length
    }
    return out
  }
  mutating func apply(_ a: Double, _ b: Double, keep: Bool) throws {
    guard a >= 0, b <= duration + 0.0001, b > a else { throw FilmError("先在时间轴上选中一段视频。") }
    let next = keep ? slice(from: a, to: b) : slice(from: 0, to: a) + slice(from: b, to: duration)
    guard next.reduce(0, { $0 + $1.length }) >= 0.1 else { throw FilmError("请至少保留 0.1 秒画面。") }
    spans = next
  }
  // Apply only fully verified content. Intersect with all previous edits,
  // so a loss inside a removed interval cannot reintroduce discarded frames.
  mutating func addTrack(_ path: ShieldPath) throws {
    guard !path.samples.isEmpty else { throw FilmError("无法定位目标，请重新框选。") }
    if let cutoff = path.lostAt, cutoff < (spans.last?.end ?? 0) {
      let safe = spans.compactMap { part -> Span? in
        let end = min(part.end, cutoff)
        return end > part.start ? Span(start: part.start, end: end) : nil
      }
      guard safe.reduce(0.0, { $0 + $1.length }) >= 0.1 else {
        throw FilmError("开头即失去目标，未应用追踪。请重新框选或用固定打码。")
      }
      spans = safe
    }
    var verified = path
    if (verified.lostAt ?? .infinity) > (spans.last?.end ?? 0) { verified.lostAt = nil }
    tracks.append(verified)
  }
  func sourceTime(_ time: Double) -> Double {
    var offset = max(0, time)
    for segment in spans {
      if offset < segment.length { return segment.start + offset }
      offset -= segment.length
    }
    return spans.last?.end ?? 0
  }
  func boxes(at time: Double) throws -> [CGRect] {
    guard masks.allSatisfy({ $0.valid && !$0.follows }) else { throw ShotError.render }
    let source = sourceTime(time)
    return masks.map(\.rect)
      + tracks.map { track in
        // The compositor asks for the neighbouring frame even at the exclusive
        // end of a cut. Use the last confirmed box for this boundary sample.
        if let cutoff = track.lostAt, let end = spans.last?.end, end <= cutoff,
          let last = track.samples.last, source >= last.time
        {
          return last.box
        }
        return track.at(source)
      }
  }
}

struct FilmMix {
  let composition: AVMutableComposition
  let mix: AVAudioMix?
  let video: AVVideoComposition?
  let duration: Double

  static func make(_ take: FilmTake, _ edits: FilmEdits) async throws -> FilmMix {
    let asset = AVURLAsset(url: take.workspace.source)
    let out = AVMutableComposition()
    guard let original = try await asset.loadTracks(withMediaType: .video).first,
      let picture = out.addMutableTrack(
        withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid),
      !edits.spans.isEmpty
    else { throw FilmError("无法读取录屏画面。") }
    let available = try await original.load(.timeRange)
    _ = try edits.boxes(at: 0)
    var cursor = CMTime.zero
    for part in edits.spans {
      let a = filmTime(part.start)
      let b = filmTime(part.end)
      guard a >= .zero, b > a, b.seconds <= available.end.seconds + 0.0001 else {
        throw FilmError("剪辑范围超出视频时长。")
      }
      let range = CMTimeRange(start: a, end: min(available.end, b))
      try picture.insertTimeRange(range, of: original, at: cursor)
      cursor = cursor + range.duration
    }
    let params = AVMutableAudioMix()
    var volumes = [AVMutableAudioMixInputParameters]()
    let enabled = take.audio.filter { edits.enabled.contains($0.kind) }
    for audio in enabled {
      let file = AVURLAsset(url: audio.url)
      guard let src = try await file.loadTracks(withMediaType: .audio).first,
        let dst = out.addMutableTrack(
          withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
      else { throw FilmError("无法读取" + audio.kind.title + "。") }
      let srcRange = try await src.load(.timeRange)
      var head = 0.0
      for part in edits.spans {
        let lo = max(part.start, audio.offset)
        let hi = min(part.end, audio.offset + srcRange.duration.seconds)
        if hi - lo > 0.0001 {
          let start = srcRange.start + filmTime(lo - audio.offset)
          let end = min(srcRange.end, srcRange.start + filmTime(hi - audio.offset))
          try dst.insertTimeRange(
            CMTimeRange(start: start, end: end), of: src, at: filmTime(head + lo - part.start))
        }
        head += part.length
      }
      if dst.segments.isEmpty {
        out.removeTrack(dst)
        continue
      }
      let settings = AVMutableAudioMixInputParameters(track: dst)
      settings.setVolume(enabled.count > 1 ? 0.65 : 1, at: .zero)
      volumes.append(settings)
    }
    params.inputParameters = volumes
    var video: AVVideoComposition?
    if !edits.masks.isEmpty || !edits.tracks.isEmpty {
      let fps = take.fps
      video = AVVideoComposition(
        asset: out,
        applyingCIFiltersWithHandler: { request in
          do {
            let time = request.compositionTime.seconds
            guard time.isFinite else { throw ShotError.render }
            // A cut at a fractional frame can straddle two source intervals.
            let delta = 1.0 / Double(fps)
            var boxes = try edits.boxes(at: time)
            if !edits.tracks.isEmpty {
              for t in [time - delta, time + delta] { boxes += try edits.boxes(at: t) }
            }
            let image = try FilmMask.cover(request.sourceImage, boxes: boxes)
            request.finish(with: image, context: nil)
          } catch { request.finish(with: error) }
        })
    }
    return FilmMix(
      composition: out, mix: volumes.isEmpty ? nil : params, video: video, duration: cursor.seconds)
  }

  // Only sample the composited edit, including every post-recording mask.
  func strip(count: Int) async throws -> [CGImage] {
    let generator = AVAssetImageGenerator(asset: composition)
    generator.videoComposition = video
    generator.maximumSize = CGSize(width: 200, height: 112)
    generator.requestedTimeToleranceBefore = .zero
    generator.requestedTimeToleranceAfter = .zero
    var frames = [CGImage]()
    for i in 0..<count {
      try Task.checkCancellation()
      let time = duration * (Double(i) + 0.5) / Double(count)
      let frame = try await generator.image(at: filmTime(time))
      frames.append(frame.image)
    }
    return frames
  }

  func playerItem() -> AVPlayerItem {
    let item = AVPlayerItem(asset: composition)
    item.audioMix = mix
    item.videoComposition = video
    return item
  }
  func export(to url: URL, progress: @escaping (Double) -> Void) async throws {
    guard
      let session = AVAssetExportSession(
        asset: composition, presetName: AVAssetExportPresetHighestQuality),
      session.supportedFileTypes.contains(.mp4)
    else { throw FilmError("MP4 编码器不可用。") }
    session.outputURL = url
    session.outputFileType = .mp4
    session.metadata = []
    session.audioMix = mix
    session.videoComposition = video
    let monitor = Task {
      while !Task.isCancelled {
        progress(Double(session.progress))
        try? await Task.sleep(for: .milliseconds(150))
      }
    }
    defer { monitor.cancel() }
    await withTaskCancellationHandler(
      operation: {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
          session.exportAsynchronously { c.resume() }
        }
      }, onCancel: { session.cancelExport() })
    try Task.checkCancellation()
    guard session.status == .completed else { throw session.error ?? FilmError("视频导出失败。") }
    let exported = AVURLAsset(url: url)
    let tracks = try await exported.loadTracks(withMediaType: .video)
    let sounds = try await exported.loadTracks(withMediaType: .audio)
    let length = try await exported.load(.duration).seconds
    guard tracks.count == 1, sounds.count == (mix == nil ? 0 : 1), abs(length - duration) < 0.15
    else {
      throw FilmError("导出文件的画面、音轨或时长不符合预期，已停止保存。")
    }
  }
}
