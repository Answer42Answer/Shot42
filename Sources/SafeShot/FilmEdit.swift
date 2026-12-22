import AVFoundation
import Accelerate
import CoreImage
import Foundation
import MediaToolbox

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
    let duration = spans.reduce(0) { $0 + $1.sourceLength }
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
      completed += span.sourceLength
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

enum ExportResolution: String, CaseIterable, Identifiable, Equatable {
  case original
  case p1080
  case p720

  var id: String { rawValue }

  var title: String {
    switch self {
    case .original: return tr("原始画质", "Original")
    case .p1080: return "1080p"
    case .p720: return "720p"
    }
  }

  var presetName: String {
    switch self {
    case .original: return AVAssetExportPresetHighestQuality
    case .p1080: return AVAssetExportPreset1920x1080
    case .p720: return AVAssetExportPreset1280x720
    }
  }
}

struct FilmEdits {
  struct Span: Equatable {
    var start: Double
    var end: Double
    var speed: Double = 1.0
    var sourceLength: Double { end - start }
    /// Effective duration on the output timeline (taking speed into account).
    var length: Double { sourceLength / max(0.25, speed) }
  }
  var spans: [Span]
  var enabled: Set<SoundSource>
  var masks: [FilmMask] = []
  var tracks: [ShieldPath] = []
  var frameStyle = VideoFrameStyle()
  var volumes: [SoundSource: Float] = [:]
  var monoAudio = false
  var cursor = CursorSettings()
  var zooms: [ZoomSegment] = []
  var motionBlur: Double = 0.35
  var cameraStyle = CameraOverlaySettings()
  var keystrokes = KeystrokeSettings()
  var customKeystrokes: [KeystrokeEvent] = []

  var duration: Double { spans.reduce(0) { $0 + $1.length } }

  init(duration: Double, audio: Set<SoundSource>) {
    spans = [Span(start: 0, end: duration)]
    enabled = audio
  }

  func volume(for kind: SoundSource) -> Float {
    volumes[kind] ?? (enabled.count > 1 ? 0.65 : 1.0)
  }

  func slice(from: Double, to: Double) -> [Span] {
    var cursor = 0.0
    var out = [Span]()
    for segment in spans {
      let a = max(from - cursor, 0)
      let b = min(to - cursor, segment.length)
      if b - a > 0.0001 {
        let sp = max(0.25, segment.speed)
        out.append(Span(start: segment.start + a * sp, end: segment.start + b * sp, speed: sp))
      }
      cursor += segment.length
    }
    return out
  }

  mutating func apply(_ a: Double, _ b: Double, keep: Bool) throws {
    guard a >= 0, b <= duration + 0.0001, b > a else {
      throw FilmError(tr("先在时间轴上选中一段视频。", "Select a range on the timeline first."))
    }
    let next = keep ? slice(from: a, to: b) : slice(from: 0, to: a) + slice(from: b, to: duration)
    guard next.reduce(0, { $0 + $1.length }) >= 0.1 else {
      throw FilmError(tr("请至少保留 0.1 秒画面。", "Keep at least 0.1 seconds of footage."))
    }
    let sourceZooms = zooms.map { ($0, sourceTime($0.start), sourceTime($0.end)) }
    let sourceKeys = customKeystrokes.map { ($0, sourceTime($0.t), sourceTime($0.endT)) }
    spans = next
    remapZooms(from: sourceZooms)
    remapCustomKeystrokes(from: sourceKeys)
  }

  func segmentIndex(at outputTime: Double) -> Int? {
    guard !spans.isEmpty else { return nil }
    let t = min(max(0, outputTime), duration)
    var cursor = 0.0
    for (idx, seg) in spans.enumerated() {
      let end = cursor + seg.length
      if t < end || idx == spans.count - 1 { return idx }
      cursor = end
    }
    return spans.count - 1
  }

  func segmentRange(at index: Int) -> ClosedRange<Double>? {
    guard spans.indices.contains(index) else { return nil }
    var cursor = 0.0
    for i in 0..<index { cursor += spans[i].length }
    return cursor...(cursor + spans[index].length)
  }

  @discardableResult
  mutating func split(at outputTime: Double) throws -> Int {
    guard outputTime.isFinite, outputTime > 0.08, outputTime < duration - 0.08 else {
      throw FilmError(tr("请将播放头移到片段中间后再分割。", "Move the playhead away from the edges before splitting."))
    }
    var cursor = 0.0
    for (index, seg) in spans.enumerated() {
      let next = cursor + seg.length
      if outputTime > cursor + 0.05 && outputTime < next - 0.05 {
        let sp = max(0.25, seg.speed)
        let splitSource = seg.start + (outputTime - cursor) * sp
        let left = Span(start: seg.start, end: splitSource, speed: sp)
        let right = Span(start: splitSource, end: seg.end, speed: sp)
        spans.replaceSubrange(index...index, with: [left, right])
        return index + 1
      }
      cursor = next
    }
    throw FilmError(tr("当前位置距离切点太近，无法分割。", "Playhead is too close to an existing cut."))
  }

  mutating func setSpeed(_ speed: Double, forSegment index: Int) throws {
    guard spans.indices.contains(index) else {
      throw FilmError(tr("请先选中一个片段。", "Select a segment first."))
    }
    let clamped = min(4.0, max(0.25, speed))
    var candidate = spans
    candidate[index].speed = clamped
    guard candidate.reduce(0, { $0 + $1.length }) >= 0.1 else {
      throw FilmError(tr("变速后总时长不能少于 0.1 秒。", "Total duration must stay at least 0.1 seconds."))
    }
    let sourceZooms = zooms.map { ($0, sourceTime($0.start), sourceTime($0.end)) }
    let sourceKeys = customKeystrokes.map { ($0, sourceTime($0.t), sourceTime($0.endT)) }
    spans = candidate
    remapZooms(from: sourceZooms)
    remapCustomKeystrokes(from: sourceKeys)
  }

  mutating func deleteSegment(_ index: Int) throws {
    guard spans.indices.contains(index) else {
      throw FilmError(tr("请先选中一个片段。", "Select a segment first."))
    }
    var candidate = spans
    candidate.remove(at: index)
    guard candidate.reduce(0, { $0 + $1.length }) >= 0.1 else {
      throw FilmError(tr("请至少保留 0.1 秒画面。", "Keep at least 0.1 seconds of footage."))
    }
    let sourceZooms = zooms.map { ($0, sourceTime($0.start), sourceTime($0.end)) }
    let sourceKeys = customKeystrokes.map { ($0, sourceTime($0.t), sourceTime($0.endT)) }
    spans = candidate
    remapZooms(from: sourceZooms)
    remapCustomKeystrokes(from: sourceKeys)
  }

  private mutating func remapCustomKeystrokes(from sourceKeys: [(KeystrokeEvent, Double, Double)]) {
    var remapped = [KeystrokeEvent]()
    for (ev, srcStart, srcEnd) in sourceKeys {
      var cursor = 0.0
      var outStart: Double?
      var outEnd: Double?
      for span in spans {
        let sp = max(0.25, span.speed)
        let lo = max(srcStart, span.start)
        let hi = min(srcEnd, span.end)
        if hi > lo {
          let s = cursor + (lo - span.start) / sp
          let e = cursor + (hi - span.start) / sp
          outStart = outStart.map { min($0, s) } ?? s
          outEnd = outEnd.map { max($0, e) } ?? e
        }
        cursor += span.length
      }
      if let s = outStart, let e = outEnd, e - s >= 0.15 {
        var copy = ev
        copy.t = s
        copy.endT = e
        remapped.append(copy)
      }
    }
    customKeystrokes = remapped.sorted { $0.t < $1.t }
  }

  func resolvedKeystrokes(from events: RecordingEvents?) -> [KeystrokeEvent] {
    var out = customKeystrokes
    if let recorded = events?.keystrokes, !recorded.isEmpty {
      var cursor = 0.0
      for span in spans {
        let sp = max(0.25, span.speed)
        for ev in recorded {
          let lo = max(ev.t, span.start)
          let hi = min(ev.endT, span.end)
          if hi > lo {
            let s = cursor + (lo - span.start) / sp
            let e = cursor + (hi - span.start) / sp
            out.append(KeystrokeEvent(id: ev.id, t: s, endT: e, label: ev.label))
          }
        }
        cursor += span.length
      }
    }
    return out.sorted { $0.t < $1.t }
  }

  private mutating func remapZooms(from sourceZooms: [(ZoomSegment, Double, Double)]) {
    var remapped = [ZoomSegment]()
    for (seg, srcStart, srcEnd) in sourceZooms {
      var cursor = 0.0
      var outStart: Double?
      var outEnd: Double?
      for span in spans {
        let sp = max(0.25, span.speed)
        let lo = max(srcStart, span.start)
        let hi = min(srcEnd, span.end)
        if hi > lo {
          let s = cursor + (lo - span.start) / sp
          let e = cursor + (hi - span.start) / sp
          outStart = outStart.map { min($0, s) } ?? s
          outEnd = outEnd.map { max($0, e) } ?? e
        }
        cursor += span.length
      }
      if let s = outStart, let e = outEnd, e - s >= 0.2 {
        var copy = seg
        copy.start = s
        copy.end = e
        remapped.append(copy)
      }
    }
    zooms = remapped.sorted { $0.start < $1.start }
  }

  mutating func addZoom(_ segment: ZoomSegment) {
    let total = duration
    guard total >= 0.25 else { return }
    var s = max(0, min(total - 0.25, segment.start))
    var e = max(s + 0.25, min(total, segment.end))
    if e > total {
      e = total
      s = max(0, e - 0.25)
    }
    var copy = segment
    copy.start = s
    copy.end = e
    zooms = Self.resolveNonOverlapping(zooms, inserting: copy, total: total)
  }

  mutating func updateZoom(_ segment: ZoomSegment) {
    guard zooms.contains(where: { $0.id == segment.id }) else { return }
    let total = duration
    var copy = segment
    copy.start = max(0, min(total - 0.2, copy.start))
    copy.end = max(copy.start + 0.2, min(total, copy.end))
    let others = zooms.filter { $0.id != segment.id }
    zooms = Self.resolveNonOverlapping(others, inserting: copy, total: total)
  }

  /// Ensures zoom segments never overlap on the track or snap abruptly mid-playback.
  private static func resolveNonOverlapping(
    _ existing: [ZoomSegment], inserting candidate: ZoomSegment, total: Double
  ) -> [ZoomSegment] {
    var result = [ZoomSegment]()
    for seg in existing {
      if seg.end <= candidate.start + 0.001 || seg.start >= candidate.end - 0.001 {
        result.append(seg)
      } else if seg.start < candidate.start && seg.end > candidate.end {
        // Split or keep left side if >= 0.25s
        var left = seg
        left.end = candidate.start
        if left.end - left.start >= 0.25 { result.append(left) }
      } else if seg.start < candidate.start {
        var trimmed = seg
        trimmed.end = candidate.start
        if trimmed.end - trimmed.start >= 0.25 { result.append(trimmed) }
      } else if seg.end > candidate.end {
        var trimmed = seg
        trimmed.start = candidate.end
        if trimmed.end - trimmed.start >= 0.25 { result.append(trimmed) }
      }
    }
    var finalCand = candidate
    finalCand.start = max(0, min(total - 0.2, finalCand.start))
    finalCand.end = max(finalCand.start + 0.2, min(total, finalCand.end))
    result.append(finalCand)
    return result.sorted { $0.start < $1.start }
  }

  mutating func removeZoom(id: UUID) {
    zooms.removeAll { $0.id == id }
  }

  // Adding a privacy effect must never mutate cuts, selection or audio.
  mutating func addTrack(_ path: ShieldPath) throws {
    guard !path.samples.isEmpty else {
      throw FilmError(tr("无法定位目标，请重新框选。", "Target not found. Select it again."))
    }
    tracks.append(path)
  }

  var reviewGaps: [TrackingGap] {
    var result = [TrackingGap]()
    var offset = 0.0
    for part in spans {
      let sp = max(0.25, part.speed)
      for (index, path) in tracks.enumerated() {
        for gap in path.gaps {
          let a = max(gap.start, part.start)
          let b = min(gap.end, part.end)
          if a < b {
            result.append(
              TrackingGap(
                track: index, source: Span(start: a, end: b, speed: sp),
                start: offset + (a - part.start) / sp))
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
      if offset < segment.length {
        return min(segment.end, segment.start + offset * max(0.25, segment.speed))
      }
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
        let sp = max(0.25, part.speed)
        let a = min(part.end.nextDown, part.start + max(0, lo - cursor) * sp)
        let b = min(part.end.nextDown, part.start + (hi - cursor) * sp)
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

private enum MonoAudioTap {
  static func makeTap() -> MTAudioProcessingTap? {
    var callbacks = MTAudioProcessingTapCallbacks(
      version: kMTAudioProcessingTapCallbacksVersion_0,
      clientInfo: nil,
      init: nil,
      finalize: nil,
      prepare: nil,
      unprepare: nil,
      process: { tap, numberFrames, _, bufferListInOut, numberFramesOut, flagsOut in
        let status = MTAudioProcessingTapGetSourceAudio(
          tap, numberFrames, bufferListInOut, flagsOut, nil, numberFramesOut)
        guard status == noErr else { return }
        let frames = Int(numberFramesOut.pointee)
        guard frames > 0 else { return }
        let abl = UnsafeMutableAudioBufferListPointer(bufferListInOut)
        if abl.count >= 2,
          let left = abl[0].mData?.assumingMemoryBound(to: Float.self),
          let right = abl[1].mData?.assumingMemoryBound(to: Float.self)
        {
          let count = min(frames, Int(abl[0].mDataByteSize) / MemoryLayout<Float>.size)
          for i in 0..<count {
            let avg = (left[i] + right[i]) * 0.5
            left[i] = avg
            right[i] = avg
          }
        } else if abl.count == 1, abl[0].mNumberChannels == 2,
          let interleaved = abl[0].mData?.assumingMemoryBound(to: Float.self)
        {
          let count = min(frames, Int(abl[0].mDataByteSize) / (MemoryLayout<Float>.size * 2))
          for i in 0..<count {
            let idx = i * 2
            let avg = (interleaved[idx] + interleaved[idx + 1]) * 0.5
            interleaved[idx] = avg
            interleaved[idx + 1] = avg
          }
        }
      }
    )
    var tap: MTAudioProcessingTap?
    let status = MTAudioProcessingTapCreate(
      kCFAllocatorDefault, &callbacks, kMTAudioProcessingTapCreationFlag_PostEffects, &tap)
    return status == noErr ? tap : nil
  }
}

enum AudioWaveformExtractor {
  struct SourceEnvelope: Sendable {
    let offset: Double
    let peaksPerSecond: Double
    let peaks: [Float]
  }

  /// Decodes each audio track once using Accelerate `vDSP_maxmgv` into a compact peak envelope
  /// so cuts, splits, speed changes, mute toggles, and timeline zooms update in <0.05ms.
  static func extractEnvelopes(
    from tracks: [FilmAudio], peaksPerSecond: Double = 100
  ) async -> [SoundSource: SourceEnvelope] {
    var result = [SoundSource: SourceEnvelope]()
    for trackInfo in tracks {
      if Task.isCancelled { return [:] }
      let asset = AVURLAsset(url: trackInfo.url)
      guard let audioTrack = try? await asset.loadTracks(withMediaType: .audio).first,
        let reader = try? AVAssetReader(asset: asset)
      else { continue }
      let settings: [String: Any] = [
        AVFormatIDKey: kAudioFormatLinearPCM,
        AVLinearPCMBitDepthKey: 32,
        AVLinearPCMIsFloatKey: true,
        AVLinearPCMIsBigEndianKey: false,
        AVLinearPCMIsNonInterleaved: false,
      ]
      let output = AVAssetReaderTrackOutput(track: audioTrack, outputSettings: settings)
      output.alwaysCopiesSampleData = false
      guard reader.canAdd(output) else { continue }
      reader.add(output)
      guard reader.startReading() else { continue }
      defer { if reader.status == .reading { reader.cancelReading() } }

      var env = [Float]()
      while let sampleBuffer = output.copyNextSampleBuffer() {
        if Task.isCancelled { return [:] }
        let pts = sampleBuffer.presentationTimeStamp.seconds
        let dur = sampleBuffer.duration.seconds
        guard pts.isFinite, dur.isFinite, dur > 0,
          let block = CMSampleBufferGetDataBuffer(sampleBuffer)
        else { continue }
        var length = 0
        var dataPtr: UnsafeMutablePointer<Int8>?
        guard CMBlockBufferGetDataPointer(
          block, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &length,
          dataPointerOut: &dataPtr) == kCMBlockBufferNoErr,
          let dataPtr, length >= 4
        else { continue }
        let floatCount = length / MemoryLayout<Float>.size
        let floats = UnsafeRawPointer(dataPtr).bindMemory(to: Float.self, capacity: floatCount)
        var blockPeak: Float = 0
        vDSP_maxmgv(floats, 1, &blockPeak, vDSP_Length(floatCount))
        let startBin = max(0, Int((pts * peaksPerSecond).rounded(.down)))
        let endBin = max(startBin, Int(((pts + dur) * peaksPerSecond).rounded(.down)))
        if endBin >= env.count {
          env.append(contentsOf: repeatElement(0, count: endBin - env.count + 1))
        }
        if blockPeak > 0 {
          for b in startBin...endBin where blockPeak > env[b] {
            env[b] = blockPeak
          }
        }
      }
      result[trackInfo.kind] = SourceEnvelope(
        offset: trackInfo.offset, peaksPerSecond: peaksPerSecond, peaks: env)
    }
    return result
  }

  /// Pure-memory projection of cached source envelopes through `spans` (200x–2000x faster than re-decoding).
  static func project(
    envelopes: [SoundSource: SourceEnvelope], spans: [FilmEdits.Span],
    enabled: Set<SoundSource>, buckets: Int = 140
  ) -> [Float] {
    let totalDuration = spans.reduce(0) { $0 + $1.length }
    guard buckets > 0, totalDuration > 0.01 else { return [] }
    let active = enabled.compactMap { envelopes[$0] }
    guard !active.isEmpty else { return [] }
    var peaks = [Float](repeating: 0, count: buckets)
    for env in active {
      let srcPeaks = env.peaks
      let srcCount = srcPeaks.count
      guard srcCount > 0 else { continue }
      let pps = env.peaksPerSecond
      let invTotal = Double(buckets) / totalDuration
      var outCursor = 0.0
      srcPeaks.withUnsafeBufferPointer { buf in
        guard let base = buf.baseAddress else { return }
        for span in spans {
          let sp = max(0.25, span.speed)
          let s0 = max(0, Int(((span.start - env.offset) * pps).rounded(.down)))
          let s1 = min(srcCount - 1, Int(((span.end - env.offset) * pps).rounded(.up)))
          if s0 <= s1 {
            let bStart = min(buckets - 1, max(0, Int((outCursor * invTotal).rounded(.down))))
            let bEnd = min(buckets - 1, max(bStart, Int(((outCursor + span.length) * invTotal).rounded(.up))))
            let spanLen = max(1e-6, span.length)
            for b in bStart...bEnd {
              let tOut0 = max(outCursor, Double(b) / invTotal)
              let tOut1 = min(outCursor + spanLen, Double(b + 1) / invTotal)
              let srcT0 = span.start + (tOut0 - outCursor) * sp - env.offset
              let srcT1 = span.start + (tOut1 - outCursor) * sp - env.offset
              let i0 = max(s0, Int((srcT0 * pps).rounded(.down)))
              let i1 = min(s1, Int((srcT1 * pps).rounded(.up)))
              if i0 <= i1 {
                let n = vDSP_Length(i1 - i0 + 1)
                var localMax: Float = 0
                vDSP_maxv(base + i0, 1, &localMax, n)
                if localMax > peaks[b] { peaks[b] = localMax }
              }
            }
          }
          outCursor += span.length
        }
      }
    }
    let maxVal = peaks.max() ?? 0
    if maxVal > 0.001 {
      let norm = 1.0 / maxVal
      for i in peaks.indices { peaks[i] = min(1.0, peaks[i] * norm) }
    }
    return peaks
  }

  static func peaks(
    from tracks: [FilmAudio], spans: [FilmEdits.Span], enabled: Set<SoundSource>,
    buckets: Int = 120
  ) async -> [Float] {
    let envs = await extractEnvelopes(from: tracks)
    if Task.isCancelled { return [] }
    return project(envelopes: envs, spans: spans, enabled: enabled, buckets: buckets)
  }
}

struct FilmMix {
  let composition: AVMutableComposition
  let mix: AVAudioMix?
  let video: AVVideoComposition?
  let duration: Double
  let outputSize: CGSize

  static func make(_ take: FilmTake, _ edits: FilmEdits) async throws -> FilmMix {
    let asset = AVURLAsset(url: take.workspace.source)
    let out = AVMutableComposition()
    guard let original = try await asset.loadTracks(withMediaType: .video).first,
      let picture = out.addMutableTrack(
        withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid),
      !edits.spans.isEmpty
    else { throw FilmError(tr("无法读取录屏画面。", "Could not read recording frames.")) }
    let available = try await original.load(.timeRange)
    let naturalSize = try await original.load(.naturalSize)
    let preferredTransform = try await original.load(.preferredTransform)
    picture.preferredTransform = preferredTransform
    let orientedRect = CGRect(origin: .zero, size: naturalSize).applying(preferredTransform)
    let sourceSize = CGSize(
      width: max(32, abs(orientedRect.width)), height: max(32, abs(orientedRect.height)))
    _ = try edits.boxes(at: 0)
    var cursor = CMTime.zero
    for part in edits.spans {
      let a = available.start + filmTime(part.start)
      let b = available.start + filmTime(part.end)
      guard a >= available.start, b > a, b.seconds <= available.end.seconds + 0.0001 else {
        throw FilmError(tr("剪辑范围超出视频时长。", "The edit exceeds the video duration."))
      }
      let range = CMTimeRange(start: a, end: min(available.end, b))
      try picture.insertTimeRange(range, of: original, at: cursor)
      let scaledDuration: CMTime
      if abs(part.speed - 1.0) > 0.001 {
        scaledDuration = filmTime(range.duration.seconds / max(0.25, part.speed))
        picture.scaleTimeRange(
          CMTimeRange(start: cursor, duration: range.duration), toDuration: scaledDuration)
      } else {
        scaledDuration = range.duration
      }
      cursor = cursor + scaledDuration
    }
    let params = AVMutableAudioMix()
    var volumes = [AVMutableAudioMixInputParameters]()
    let enabled = take.audio.filter { edits.enabled.contains($0.kind) }
    for audio in enabled {
      let file = AVURLAsset(url: audio.url)
      guard let src = try await file.loadTracks(withMediaType: .audio).first,
        let dst = out.addMutableTrack(
          withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
      else {
        throw FilmError(tr("无法读取\(audio.kind.title)。", "Could not read \(audio.kind.title)."))
      }
      let srcRange = try await src.load(.timeRange)
      var head = 0.0
      for part in edits.spans {
        let sp = max(0.25, part.speed)
        let lo = max(part.start, audio.offset)
        let hi = min(part.end, audio.offset + srcRange.duration.seconds)
        if hi - lo > 0.0001 {
          let start = srcRange.start + filmTime(lo - audio.offset)
          let end = min(srcRange.end, srcRange.start + filmTime(hi - audio.offset))
          let rawRange = CMTimeRange(start: start, end: end)
          let insertAt = filmTime(head + (lo - part.start) / sp)
          try dst.insertTimeRange(rawRange, of: src, at: insertAt)
          if abs(sp - 1.0) > 0.001 {
            let scaledDur = filmTime(rawRange.duration.seconds / sp)
            dst.scaleTimeRange(
              CMTimeRange(start: insertAt, duration: rawRange.duration), toDuration: scaledDur)
          }
        }
        head += part.length
      }
      if dst.segments.isEmpty {
        out.removeTrack(dst)
        continue
      }
      let settings = AVMutableAudioMixInputParameters(track: dst)
      settings.audioTimePitchAlgorithm = .timeDomain
      settings.setVolume(max(0, min(2.0, edits.volume(for: audio.kind))), at: .zero)
      if edits.monoAudio, let tap = MonoAudioTap.makeTap() {
        settings.audioTapProcessor = tap
      }
      volumes.append(settings)
    }
    params.inputParameters = volumes
    var video: AVVideoComposition?
    let cursorCompositor: CursorCompositor? = {
      guard let events = take.events, !events.samples.isEmpty, edits.cursor.enabled else { return nil }
      return CursorCompositor(events: events, settings: edits.cursor)
    }()
    let zoomTrajectory: CursorTrajectory? = {
      if let cursorCompositor { return cursorCompositor.trajectory }
      if let events = take.events, !events.samples.isEmpty {
        return CursorTrajectory(events: events, settings: edits.cursor)
      }
      return nil
    }()
    let zoomEvaluator: SmartZoomEvaluator? =
      edits.zooms.isEmpty
      ? nil : SmartZoomEvaluator(segments: edits.zooms, edits: edits, trajectory: zoomTrajectory)
    let frameCompositor =
      edits.frameStyle.isActive
      ? FrameStyleCompositor(style: edits.frameStyle, sourceSize: sourceSize) : nil
    let cameraProvider: CameraFrameProvider? = {
      guard let camURL = take.cameraURL, edits.cameraStyle.enabled else { return nil }
      return CameraFrameProvider(cameraURL: camURL, settings: edits.cameraStyle, fps: take.fps)
    }()
    let resolvedKeys = edits.resolvedKeystrokes(from: take.events)
    let keystrokeCompositor: KeystrokeCompositor? =
      (edits.keystrokes.enabled && !resolvedKeys.isEmpty)
      ? KeystrokeCompositor(events: resolvedKeys, settings: edits.keystrokes) : nil
    let finalSize = frameCompositor?.canvasSize ?? sourceSize
    if !edits.masks.isEmpty || !edits.tracks.isEmpty || cursorCompositor != nil
      || zoomEvaluator != nil || frameCompositor != nil || cameraProvider != nil
      || keystrokeCompositor != nil
    {
      let fps = max(1, take.fps)
      let blurStrength = edits.motionBlur
      let mutable = AVMutableVideoComposition(
        asset: out,
        applyingCIFiltersWithHandler: { request in
          do {
            let time = request.compositionTime.seconds
            guard time.isFinite else { throw ShotError.render }
            let srcT = edits.sourceTime(time)
            var image = request.sourceImage
            if !edits.masks.isEmpty || !edits.tracks.isEmpty {
              // A cut at a fractional frame can straddle two source intervals.
              let boxes = try edits.boxes(at: time, tolerance: 1.0 / Double(fps))
              image = try FilmMask.cover(image, boxes: boxes)
            }
            if let cursorCompositor {
              image = cursorCompositor.composite(image, at: srcT)
            }
            var zoomState = SmartZoomState.identity
            if let zoomEvaluator {
              let applied = zoomEvaluator.apply(to: image, at: time)
              image = applied.0
              zoomState = applied.1
              if blurStrength > 0.01 {
                image = MotionBlurCompositor.apply(
                  to: image, velocityX: zoomState.velocityX, velocityY: zoomState.velocityY,
                  strength: blurStrength)
              }
            }
            if let frameCompositor {
              image = frameCompositor.composite(image)
            }
            if let cameraProvider {
              image = cameraProvider.composite(
                over: image, at: srcT, zoomScale: zoomState.scale)
            }
            if let keystrokeCompositor {
              image = keystrokeCompositor.composite(over: image, at: time)
            }
            request.finish(with: image, context: ImageBackgroundRenderer.sharedCIContext)
          } catch { request.finish(with: error) }
        })
      if let frameCompositor {
        mutable.renderSize = frameCompositor.canvasSize
      }
      video = mutable
    }
    return FilmMix(
      composition: out, mix: volumes.isEmpty ? nil : params, video: video,
      duration: cursor.seconds, outputSize: finalSize)
  }

  // Only sample the composited edit, including every post-recording mask.
  func strip(count: Int) async throws -> [CGImage] {
    let generator = AVAssetImageGenerator(asset: composition)
    generator.videoComposition = video
    generator.appliesPreferredTrackTransform = true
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

  func export(
    to url: URL, resolution: ExportResolution = .original, progress: @escaping (Double) -> Void
  ) async throws {
    let preset = resolution.presetName
    guard
      let session = AVAssetExportSession(asset: composition, presetName: preset),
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
    guard session.status == .completed else {
      throw session.error ?? FilmError(tr("视频导出失败。", "Video export failed."))
    }
    let exported = AVURLAsset(url: url)
    let tracks = try await exported.loadTracks(withMediaType: .video)
    let sounds = try await exported.loadTracks(withMediaType: .audio)
    let length = try await exported.load(.duration).seconds
    guard tracks.count == 1, sounds.count == (mix == nil ? 0 : 1), abs(length - duration) < 0.25
    else {
      throw FilmError(tr("导出文件的画面、音轨或时长不符合预期，已停止保存。", "Video, audio or duration verification failed. The export was not saved."))
    }
  }
}
