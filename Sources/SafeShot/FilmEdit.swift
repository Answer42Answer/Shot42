import AVFoundation
import CoreImage
import Foundation

struct ShieldPath {
  struct Sample {
    let time: Double
    // Missing observations always use an opaque full-frame cover. Only an
    // explicitly reviewed "no target" interval is allowed to have no box.
    let box: CGRect?
  }
  var samples: [Sample] = []
  var gaps: [FilmEdits.Span] = []

  // Include every sample that could supply this composition frame, even for
  // variable frame rates. Keep distant rectangles separate across jumps.
  func collect(from start: Double, through end: Double, into boxes: inout [CGRect]) {
    var lo = 0
    var hi = samples.count
    while lo < hi {
      let m = (lo + hi) / 2
      if samples[m].time <= start { lo = m + 1 } else { hi = m }
    }
    guard lo > 0 else {
      boxes = [FilmMask.unit]
      return
    }
    var index = lo - 1
    while index < samples.count && samples[index].time <= end {
      if let box = samples[index].box {
        if box == FilmMask.unit {
          boxes = [FilmMask.unit]
          return
        }
        if !boxes.contains(box) { boxes.append(box) }
      }
      index += 1
    }
  }

  static func analyze(
    _ url: URL, box: CGRect, spans requested: [FilmEdits.Span]? = nil,
    progress: @escaping (Double) -> Void
  ) async throws -> ShieldPath {
    let asset = AVURLAsset(url: url)
    guard let track = try await asset.loadTracks(withMediaType: .video).first else {
      throw ShotError.lost
    }
    let available = try await track.load(.timeRange)
    let spans = requested ?? [.init(start: available.start.seconds, end: available.end.seconds)]
    let duration = spans.reduce(0) { $0 + $1.length }
    guard !spans.isEmpty, duration.isFinite, duration > 0 else { throw ShotError.lost }
    var result = ShieldPath()
    var tracker: EditTracker?
    let context = CIContext(options: [.cacheIntermediates: false])
    var completed = 0.0
    // Decode only the intervals that are still in the edit. Keep original
    // timestamps so a later trim, undo or redo doesn't move a mask.
    for span in spans {
      try Task.checkCancellation()
      let reader = try AVAssetReader(asset: asset)
      reader.timeRange = CMTimeRange(start: filmTime(span.start), end: filmTime(span.end))
      let output = AVAssetReaderTrackOutput(
        track: track,
        outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
      output.alwaysCopiesSampleData = false
      guard reader.canAdd(output) else { throw FilmError(tr("此视频无法读取。", "Could not open this video.")) }
      reader.add(output)
      guard reader.startReading() else { throw reader.error ?? ShotError.lost }
      defer { if reader.status == .reading { reader.cancelReading() } }
      var firstInSpan = true
      var missingSince: Double?
      while let sample = output.copyNextSampleBuffer() {
        try Task.checkCancellation()
        guard let buffer = sample.imageBuffer else { throw ShotError.lost }
        let pts = sample.presentationTimeStamp.seconds
        guard pts.isFinite else { throw ShotError.lost }
        if pts >= span.end { continue }
        let time = firstInSpan ? span.start : max(span.start, pts)
        let target: CGRect? = try autoreleasepool {
          if let tracker { return tracker.next(buffer, afterCut: firstInSpan) }
          // WindowMotion compares raw decoded BGRA bytes. Tag the reference as
          // sRGB so creating its CGImage doesn't apply a video transfer curve
          // to just the first frame, making even identical patches disagree.
          let ci = CIImage(
            cvPixelBuffer: buffer, options: [.colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!])
          guard let first = context.createCGImage(ci, from: ci.extent) else {
            throw ShotError.render
          }
          tracker = try EditTracker(box: box, image: first)
          return box
        }
        firstInSpan = false
        if target == nil {
          if missingSince == nil { missingSince = time }
        } else if let start = missingSince {
          result.gaps.append(.init(start: start, end: time))
          missingSince = nil
        }
        result.samples.append(.init(time: time, box: target ?? FilmMask.unit))
        if result.samples.count % 6 == 0 {
          progress(min(1, (completed + time - span.start) / duration))
        }
      }
      guard reader.status == .completed else { throw reader.error ?? ShotError.lost }
      if firstInSpan {
        result.samples.append(.init(time: span.start, box: FilmMask.unit))
        missingSince = span.start
      }
      if let start = missingSince {
        result.gaps.append(.init(start: start, end: span.end))
      }
      completed += span.length
    }
    guard tracker != nil else { throw ShotError.lost }
    progress(1)
    return result
  }

  // Replace exactly the reviewed interval. If a subsequent cut split the
  // original gap, the other side is still protected and flagged for review.
  mutating func repair(_ range: FilmEdits.Span, with patch: ShieldPath) throws {
    guard let original = gaps.first(where: { $0.start <= range.start && $0.end >= range.end }),
      range.end > range.start, patch.samples.first?.time == range.start,
      patch.samples.allSatisfy({ $0.time >= range.start && $0.time < range.end })
    else { throw FilmError(tr("选段已变化，请重新选择需要复核的片段。", "The edit changed. Select the segment for review again.")) }
    samples.removeAll { $0.time >= range.start && $0.time < range.end }
    if range.end < original.end && !samples.contains(where: { $0.time == range.end }) {
      samples.append(.init(time: range.end, box: FilmMask.unit))
    }
    samples += patch.samples
    samples.sort { $0.time < $1.time }
    var remaining = patch.gaps
    for gap in gaps {
      if gap.end <= range.start || gap.start >= range.end {
        remaining.append(gap)
      } else {
        if gap.start < range.start { remaining.append(.init(start: gap.start, end: range.start)) }
        if gap.end > range.end { remaining.append(.init(start: range.end, end: gap.end)) }
      }
    }
    gaps = remaining.sorted { $0.start < $1.start }
  }
}

struct TrackingGap: Identifiable {
  let track: Int
  let source: FilmEdits.Span
  let start: Double
  var end: Double { start + source.length }
  var id: String { "\(track)-\(source.start)" }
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
    guard a >= 0, b <= duration + 0.0001, b > a else { throw FilmError(tr("先在时间轴上选中一段视频。", "Select a range on the timeline first.")) }
    let next = keep ? slice(from: a, to: b) : slice(from: 0, to: a) + slice(from: b, to: duration)
    guard next.reduce(0, { $0 + $1.length }) >= 0.1 else { throw FilmError(tr("请至少保留 0.1 秒画面。", "Keep at least 0.1 seconds of footage.")) }
    spans = next
  }
  // Adding a privacy effect must never mutate cuts, selection or audio.
  mutating func addTrack(_ path: ShieldPath) throws {
    guard !path.samples.isEmpty else { throw FilmError(tr("无法定位目标，请重新框选。", "Target not found. Select it again.")) }
    tracks.append(path)
  }

  var reviewGaps: [TrackingGap] {
    var result = [TrackingGap]()
    var offset = 0.0
    for part in spans {
      for (index, path) in tracks.enumerated() {
        for gap in path.gaps {
          let a = max(gap.start, part.start)
          let b = min(gap.end, part.end)
          if a < b {
            result.append(
              TrackingGap(
                track: index, source: Span(start: a, end: b),
                start: offset + (a - part.start)))
          }
        }
      }
      offset += part.length
    }
    return result.sorted { $0.start < $1.start }
  }

  func sourceTime(_ time: Double) -> Double {
    var offset = max(0, time)
    for segment in spans {
      if offset < segment.length { return segment.start + offset }
      offset -= segment.length
    }
    return spans.last?.end ?? 0
  }
  func boxes(at time: Double, tolerance: Double = 0) throws -> [CGRect] {
    guard time.isFinite, tolerance.isFinite, tolerance >= 0, duration > 0,
      masks.allSatisfy({ $0.valid && !$0.follows })
    else { throw ShotError.render }
    var boxes = masks.map(\.rect)
    guard !tracks.isEmpty else { return boxes }
    let center = min(max(time, 0), duration.nextDown)
    let lo = center - tolerance
    let hi = center + tolerance
    var cursor = 0.0
    for part in spans {
      if cursor > hi { break }
      let next = cursor + part.length
      if next > lo {
        let a = min(part.end.nextDown, part.start + max(0, lo - cursor))
        let b = min(part.end.nextDown, part.start + (hi - cursor))
        for path in tracks {
          path.collect(from: a, through: b, into: &boxes)
          if boxes.first == FilmMask.unit { return [FilmMask.unit] }
        }
      }
      cursor = next
    }
    return boxes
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
    else { throw FilmError(tr("无法读取录屏画面。", "Could not read recording frames.")) }
    let available = try await original.load(.timeRange)
    _ = try edits.boxes(at: 0)
    var cursor = CMTime.zero
    for part in edits.spans {
      let a = filmTime(part.start)
      let b = filmTime(part.end)
      guard a >= .zero, b > a, b.seconds <= available.end.seconds + 0.0001 else {
        throw FilmError(tr("剪辑范围超出视频时长。", "The edit exceeds the video duration."))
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
      else { throw FilmError(tr("无法读取\(audio.kind.title)。", "Could not read \(audio.kind.title).")) }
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
            let boxes = try edits.boxes(at: time, tolerance: 1.0 / Double(fps))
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
    else { throw FilmError(tr("MP4 编码器不可用。", "MP4 encoder unavailable.")) }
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
    guard session.status == .completed else { throw session.error ?? FilmError(tr("视频导出失败。", "Video export failed.")) }
    let exported = AVURLAsset(url: url)
    let tracks = try await exported.loadTracks(withMediaType: .video)
    let sounds = try await exported.loadTracks(withMediaType: .audio)
    let length = try await exported.load(.duration).seconds
    guard tracks.count == 1, sounds.count == (mix == nil ? 0 : 1), abs(length - duration) < 0.15
    else {
      throw FilmError(tr("导出文件的画面、音轨或时长不符合预期，已停止保存。", "Video, audio or duration verification failed. The export was not saved."))
    }
  }
}
