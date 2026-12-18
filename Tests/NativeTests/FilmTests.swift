import AVFoundation
import XCTest

@testable import SafeShot

final class FilmTests: XCTestCase {
  static func buffer(x: Int = 48, top: Int = 40, secret: UInt8 = 100, show: Bool = true) throws
    -> CVPixelBuffer
  {
    var b: CVPixelBuffer?
    XCTAssertEqual(
      CVPixelBufferCreate(
        nil, 480, 270, kCVPixelFormatType_32BGRA,
        [kCVPixelBufferIOSurfacePropertiesKey as String: [:]] as CFDictionary, &b), kCVReturnSuccess
    )
    let buf = try XCTUnwrap(b)
    CVPixelBufferLockBaseAddress(buf, [])
    defer { CVPixelBufferUnlockBaseAddress(buf, []) }
    let data = CVPixelBufferGetBaseAddress(buf)!.assumingMemoryBound(to: UInt8.self)
    let row = CVPixelBufferGetBytesPerRow(buf)
    memset(data, 255, row * 270)
    if show {
      for y in 40..<102 {
        for i in 0..<104 {
          let p = data + (y - 40 + top) * row + (x + i) * 4
          p[0] = UInt8((i * 17 + y * 7) % 200)
          p[1] = (i / 9 + y / 14) % 2 == 0 ? 200 : 20
          p[2] = secret
        }
      }
    }
    return buf
  }
  static let box = CGRect(x: 48.0 / 480, y: 40.0 / 270, width: 104.0 / 480, height: 62.0 / 270)
  func testClockAndCutMapping() throws {
    var time = FilmClock()
    time.begin(at: 100)
    time.setPaused(true, at: 101)
    XCTAssertNil(time.timestamp(102))
    time.setPaused(false, at: 104)
    XCTAssertNil(time.timestamp(103.99))
    XCTAssertEqual(time.timestamp(104.5), 1.5)
    var edits = FilmEdits(duration: 12, audio: [])
    try edits.apply(2, 5, keep: false)
    try edits.apply(1, 8, keep: true)
    XCTAssertEqual(edits.duration, 7)
    XCTAssertEqual(edits.sourceTime(0), 1)
    XCTAssertEqual(edits.sourceTime(1.5), 5.5)
    XCTAssertThrowsError(try edits.apply(0, 7, keep: false))
    XCTAssertEqual(edits.duration, 7)
    let px = try CaptureTarget.dimensions(CGSize(width: 2560, height: 1440), scale: 2)
    XCTAssertEqual(px, CGSize(width: 3840, height: 2160))
  }
  func testGuardFillsSelectedPixelsBeforeEncoding() throws {
    let filter = try VideoGuard([FilmMask(rect: Self.box)], reference: nil)
    let a = try Self.buffer()
    let b = try Self.buffer()
    try filter.render(Self.buffer(secret: 0), into: a)
    try filter.render(Self.buffer(secret: 255), into: b)
    for buf in [a, b] { CVPixelBufferLockBaseAddress(buf, .readOnly) }
    defer { for buf in [a, b] { CVPixelBufferUnlockBaseAddress(buf, .readOnly) } }
    let row = CVPixelBufferGetBytesPerRow(a)
    let ptr = CVPixelBufferGetBaseAddress(a)!.assumingMemoryBound(to: UInt8.self)
    for y in 0..<270 {
      XCTAssertEqual(memcmp(ptr + y * row, CVPixelBufferGetBaseAddress(b)! + row * y, 480 * 4), 0)
    }
    for y in 40..<102 {
      for x in 48..<152 {
        XCTAssertTrue((85...216).contains(ptr[y * row + 4 * x + 2]))
        XCTAssertEqual(ptr[y * row + 4 * x + 3], 255)
      }
    }
    XCTAssertEqual(ptr[220 * row + 4 * 100], 255)
    XCTAssertThrowsError(try VideoGuard([FilmMask(rect: .zero)], reference: nil))
  }
  func testRegionTracksFastDiagonalWindowDragsAndReversals() throws {
    let ci = CIImage(cvPixelBuffer: try Self.buffer(secret: 0))
    let ref = try XCTUnwrap(CIContext().createCGImage(ci, from: ci.extent))
    let filter = try VideoGuard([FilmMask(rect: Self.box, follows: true)], reference: ref)
    let out = try Self.buffer()
    for (x, y) in [(48, 40), (66, 59), (155, 92), (343, 185), (72, 8), (2, 202), (191, 61)] {
      try filter.render(Self.buffer(x: x, top: y, secret: 0), into: out)
      XCTAssertFalse(filter.blocked, "lost at (\(x), \(y))")
      CVPixelBufferLockBaseAddress(out, .readOnly)
      defer { CVPixelBufferUnlockBaseAddress(out, .readOnly) }
      let p = CVPixelBufferGetBaseAddress(out)!.assumingMemoryBound(to: UInt8.self)
      let row = CVPixelBufferGetBytesPerRow(out)
      for j in y..<(y + 62) {
        XCTAssertTrue(
          (x..<(x + 104)).allSatisfy { (85...216).contains(p[j * row + 4 * $0 + 2]) },
          "uncovered row \(j) at (\(x), \(y))")
      }
      XCTAssertEqual(p[(y > 100 ? 0 : 269) * row + 4 * 479], 255)
    }
  }

  func testTrackerBlocksMissingFramesAndReacquiresMovingTarget() throws {
    let ci = CIImage(cvPixelBuffer: try Self.buffer())
    let ref = try XCTUnwrap(CIContext().createCGImage(ci, from: ci.extent))
    let filter = try VideoGuard([FilmMask(rect: Self.box, follows: true)], reference: ref)
    let out = try Self.buffer()
    for i in 0..<12 {
      try filter.render(Self.buffer(x: 48 + 3 * i), into: out)
      XCTAssertFalse(filter.blocked, "lost at \(i)")
      CVPixelBufferLockBaseAddress(out, .readOnly)
      let p = CVPixelBufferGetBaseAddress(out)!.assumingMemoryBound(to: UInt8.self)
      let row = CVPixelBufferGetBytesPerRow(out)
      XCTAssertTrue((85...216).contains(p[row * 60 + 4 * (150 + 3 * i) + 2]))
      XCTAssertEqual(p[row * 200], 255)
      CVPixelBufferUnlockBaseAddress(out, .readOnly)
    }
    XCTAssertThrowsError(try filter.render(Self.buffer(show: false), into: out))
    XCTAssertTrue(filter.blocked)
    try filter.render(Self.buffer(x: 260, top: 112), into: out)
    XCTAssertFalse(filter.blocked)
  }
  func testTrackingLossPreservesVerifiedMovieWithoutBlackTail() async throws {
    let ci = CIImage(cvPixelBuffer: try Self.buffer())
    let ref = try XCTUnwrap(CIContext().createCGImage(ci, from: ci.extent))
    let opts = RecordOptions(masks: [FilmMask(rect: Self.box, follows: true)])
    let capture = try FilmCapture(size: ci.extent.size, options: opts, reference: ref)
    let t = hostSeconds()
    var issue = ""
    capture.onInterruption = { issue = $0 }
    for i in 0..<24 {
      try capture.push(Self.buffer(x: 48 + max(0, i - 12) * 2), hostTime: t + Double(i) / 30)
      try await Task.sleep(for: .milliseconds(8))
    }
    try capture.push(Self.buffer(show: false), hostTime: t + 0.8)
    XCTAssertTrue(issue.isEmpty)
    try capture.push(Self.buffer(show: false), hostTime: t + 1.5)
    let finished = try await capture.finish(now: t + 6)
    let take = try XCTUnwrap(finished)
    XCTAssertTrue(take.warnings.contains { $0.contains("裁去末尾") })
    let asset = AVURLAsset(url: take.workspace.source)
    let tracks = try await asset.loadTracks(withMediaType: .video)
    let track = try XCTUnwrap(tracks.first)
    let range = try await track.load(.timeRange)
    XCTAssertEqual(range.duration.seconds, 0.8, accuracy: 0.01)
    let reader = try AVAssetReader(asset: asset)
    let decoder = AVAssetReaderTrackOutput(
      track: track,
      outputSettings: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
      ])
    reader.add(decoder)
    XCTAssertTrue(reader.startReading())
    var count = 0
    while let sample = decoder.copyNextSampleBuffer(), let frame = sample.imageBuffer {
      CVPixelBufferLockBaseAddress(frame, .readOnly)
      defer { CVPixelBufferUnlockBaseAddress(frame, .readOnly) }
      let p = CVPixelBufferGetBaseAddress(frame)!.assumingMemoryBound(to: UInt8.self)
      let row = CVPixelBufferGetBytesPerRow(frame)
      let x = 48 + max(0, Int((sample.presentationTimeStamp.seconds * 30).rounded()) - 12) * 2
      XCTAssertGreaterThan(p[row * 225 + 4 * 300], 220)
      XCTAssertTrue((70...235).contains(p[row * 60 + 4 * (x + 99) + 2]))
      count += 1
    }
    XCTAssertEqual(reader.status, .completed)
    XCTAssertGreaterThan(count, 12)
    print("TRACK decoded \(count) verified frames, no black tail")
  }

  func testLiveDragHoldsAndResumesInTheSameMovie() async throws {
    let ci = CIImage(cvPixelBuffer: try Self.buffer(secret: 0))
    let ref = try XCTUnwrap(CIContext().createCGImage(ci, from: ci.extent))
    let capture = try FilmCapture(
      size: ci.extent.size,
      options: .init(masks: [FilmMask(rect: Self.box, follows: true)]), reference: ref)
    let t = hostSeconds()
    var holds = [Bool]()
    var starts = 0
    capture.onFirstFrame = { starts += 1 }
    capture.onTrackingHold = { holds.append($0) }
    capture.onInterruption = { XCTFail("Unexpected interruption \($0)") }
    let frames = [
      (48, 40), (86, 60), (171, 84), (223, 150), (301, 165), (72, 20), (0, 0), (0, 0), (0, 0),
      (303, 121), (277, 142), (190, 139), (86, 147), (43, 54), (43, 54),
    ]
    for (i, pos) in frames.enumerated() {
      try capture.push(
        Self.buffer(x: pos.0, top: pos.1, secret: 0, show: pos.0 > 0),
        hostTime: t + Double(i) / 30)
      try await Task.sleep(for: .milliseconds(15))
    }
    XCTAssertEqual(starts, 1)
    XCTAssertEqual(holds, [true, false])
    let result = try await capture.finish(now: t + 0.5)
    let take = try XCTUnwrap(result)
    XCTAssertTrue(take.warnings.contains { $0.contains("恢复") })
    let asset = AVURLAsset(url: take.workspace.source)
    let tracks = try await asset.loadTracks(withMediaType: .video)
    let track = try XCTUnwrap(tracks.first)
    let duration = try await track.load(.timeRange).duration.seconds
    XCTAssertEqual(duration, 0.5, accuracy: 0.01)
    let reader = try AVAssetReader(asset: asset)
    let decoder = AVAssetReaderTrackOutput(
      track: track,
      outputSettings: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
      ])
    reader.add(decoder)
    XCTAssertTrue(reader.startReading())
    var decoded = [Int]()
    while let sample = decoder.copyNextSampleBuffer(), let frame = sample.imageBuffer {
      let i = Int((sample.presentationTimeStamp.seconds * 30).rounded())
      guard frames.indices.contains(i), frames[i].0 > 0 else {
        XCTFail("Unverified frame at \(i)")
        continue
      }
      decoded.append(i)
      CVPixelBufferLockBaseAddress(frame, .readOnly)
      defer { CVPixelBufferUnlockBaseAddress(frame, .readOnly) }
      let p = CVPixelBufferGetBaseAddress(frame)!.assumingMemoryBound(to: UInt8.self)
      let row = CVPixelBufferGetBytesPerRow(frame)
      let (x, y) = frames[i]
      XCTAssertTrue(
        (y..<(y + 62)).allSatisfy { j in
          (x..<(x + 104)).allSatisfy { p[j * row + 4 * $0 + 2] > 40 }
        }, "Unmasked pixels in frame \(i)")
      XCTAssertGreaterThan(p[260 * row + 4 * 465], 230)
    }
    XCTAssertEqual(reader.status, .completed)
    XCTAssertTrue(decoded.contains(5) && decoded.contains(9) && decoded.contains(14))
    print("DRAG decoded verified frames: \(decoded)")
  }

  func testInitialMissWaitsForFirstVerifiedFrame() async throws {
    let ci = CIImage(cvPixelBuffer: try Self.buffer())
    let ref = try XCTUnwrap(CIContext().createCGImage(ci, from: ci.extent))
    let capture = try FilmCapture(
      size: ci.extent.size,
      options: .init(masks: [FilmMask(rect: Self.box, follows: true)]), reference: ref)
    var holds = [Bool]()
    var starts = 0
    capture.onInterruption = { XCTFail($0) }
    capture.onFirstFrame = { starts += 1 }
    capture.onTrackingHold = { holds.append($0) }
    let t = hostSeconds()
    try capture.push(Self.buffer(show: false), hostTime: t)
    XCTAssertEqual(starts, 0)
    try capture.push(Self.buffer(x: 265, top: 178), hostTime: t + 0.5)
    XCTAssertEqual(starts, 1)
    XCTAssertEqual(holds, [true, false])
    let finished = try await capture.finish(now: t + 1)
    let take = try XCTUnwrap(finished)
    let duration = try await AVURLAsset(url: take.workspace.source).load(.duration)
    XCTAssertEqual(duration.seconds, 0.5, accuracy: 0.01)
  }

  func testMissingFirstTargetDoesNotCreateBlackMovie() async throws {
    let ci = CIImage(cvPixelBuffer: try Self.buffer())
    let ref = try XCTUnwrap(CIContext().createCGImage(ci, from: ci.extent))
    let capture = try FilmCapture(
      size: ci.extent.size,
      options: .init(masks: [
        FilmMask(rect: Self.box, follows: true)
      ]), reference: ref)
    try capture.push(Self.buffer(show: false), hostTime: hostSeconds())
    do {
      _ = try await capture.finish()
      XCTFail("No verified frame was captured")
    } catch { XCTAssertTrue(error.localizedDescription.contains("第一帧")) }
  }

  func testPostTrackingNeverChangesPreviousCutsOrAudio() throws {
    var edits = FilmEdits(duration: 8, audio: [.microphone])
    try edits.apply(2, 4, keep: false)
    let spans = edits.spans
    let path = ShieldPath(
      samples: [
        .init(time: 0, box: Self.box), .init(time: 0.01, box: FilmMask.unit),
        .init(time: 4, box: Self.box), .init(time: 5, box: FilmMask.unit),
      ], gaps: [.init(start: 0.01, end: 2), .init(start: 5, end: 8)])
    try edits.addTrack(path)
    XCTAssertEqual(edits.spans, spans)
    XCTAssertEqual(edits.enabled, [.microphone])
    XCTAssertEqual(edits.duration, 6)
    XCTAssertEqual(edits.sourceTime(2.5), 4.5)
    XCTAssertEqual(try edits.boxes(at: 2.5), [Self.box])
    XCTAssertEqual(try edits.boxes(at: edits.duration), [FilmMask.unit])
    XCTAssertEqual(edits.reviewGaps.map(\.start), [0.01, 3])
    try edits.apply(3.5, 4.5, keep: false)
    XCTAssertEqual(edits.reviewGaps.count, 3)
    let gap = edits.reviewGaps[1]
    try edits.tracks[0].repair(
      gap.source,
      with: ShieldPath(samples: [
        .init(time: gap.source.start, box: Self.box)
      ]))
    XCTAssertEqual(try edits.boxes(at: 3.2), [Self.box])
    XCTAssertEqual(try edits.boxes(at: 4.1), [FilmMask.unit])
    XCTAssertEqual(edits.reviewGaps.count, 2)
    XCTAssertEqual(edits.duration, 5)
  }

  static func sample(_ start: Double, frequency: Double) throws -> CMSampleBuffer {
    let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1))
    let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1600))
    buffer.frameLength = 1600
    for i in 0..<1600 {
      buffer.floatChannelData![0][i] = Float(
        0.2 * sin(2 * Double.pi * frequency * (start + Double(i) / 48000)))
    }
    var t = CMSampleTimingInfo(
      duration: CMTime(value: 1, timescale: 48000), presentationTimeStamp: filmTime(start),
      decodeTimeStamp: .invalid)
    var sample: CMSampleBuffer?
    let status = CMSampleBufferCreate(
      allocator: kCFAllocatorDefault, dataBuffer: nil, dataReady: false, makeDataReadyCallback: nil,
      refcon: nil, formatDescription: format.formatDescription, sampleCount: 1600,
      sampleTimingEntryCount: 1, sampleTimingArray: &t, sampleSizeEntryCount: 0,
      sampleSizeArray: nil, sampleBufferOut: &sample)
    XCTAssertEqual(status, noErr)
    let result = try XCTUnwrap(sample)
    XCTAssertEqual(
      CMSampleBufferSetDataBufferFromAudioBufferList(
        result, blockBufferAllocator: nil, blockBufferMemoryAllocator: nil, flags: 0,
        bufferList: buffer.audioBufferList), noErr)
    return result
  }
  // Decode the actual MP4. A single AAC track alone doesn't prove both sources survived.
  private func verifyTones(_ asset: AVURLAsset, _ track: AVAssetTrack, system: Bool) throws {
    let reader = try AVAssetReader(asset: asset)
    let output = AVAssetReaderTrackOutput(
      track: track,
      outputSettings: [
        AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48000, AVNumberOfChannelsKey: 1,
        AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false,
      ])
    reader.add(output)
    XCTAssertTrue(reader.startReading())
    defer { reader.cancelReading() }
    var pcm = [Float]()
    while pcm.count < 14400, let sample = output.copyNextSampleBuffer(),
      let data = sample.dataBuffer
    {
      let n = CMBlockBufferGetDataLength(data)
      var chunk = [Float](repeating: 0, count: n / 4)
      let code = chunk.withUnsafeMutableBytes {
        CMBlockBufferCopyDataBytes(data, atOffset: 0, dataLength: n, destination: $0.baseAddress!)
      }
      XCTAssertEqual(code, noErr)
      pcm += chunk
    }
    guard pcm.count >= 14400 else { return XCTFail("missing decoded audio") }
    func magnitude(_ hz: Double) -> Double {
      var x = 0.0
      var y = 0.0
      for i in 4800..<14400 {
        let angle = Double(i) * 2 * .pi * hz / 48000
        x += Double(pcm[i]) * cos(angle)
        y += Double(pcm[i]) * sin(angle)
      }
      return hypot(x, y) / 4800
    }
    let mic = magnitude(440)
    let sound = magnitude(660)
    print(String(format: "MIX 440 Hz %.4f / 660 Hz %.4f", mic, sound))
    XCTAssertGreaterThan(mic, 0.035)
    if system { XCTAssertGreaterThan(sound, 0.035) } else { XCTAssertLessThan(sound, 0.005) }
  }

  private func recordedSample(
    missing: IndexSet = [], jumpAt: Int = 60, secret: UInt8 = 100, newColor: UInt8? = nil
  ) async throws -> FilmTake {
    let capture = try FilmCapture(
      size: CGSize(width: 480, height: 270), options: RecordOptions(mic: true, system: true),
      reference: nil)
    let start = hostSeconds() - 2
    for i in 0..<60 {
      let t = start + Double(i) / 30
      try capture.push(
        Self.buffer(
          x: 48 + i + (i >= jumpAt ? 200 : 0), secret: (i >= jumpAt ? newColor : nil) ?? secret,
          show: !missing.contains(i)), hostTime: t)
      capture.consumeAudio(try Self.sample(t, frequency: 440), kind: .microphone)
      capture.consumeAudio(try Self.sample(t, frequency: 660), kind: .system)
      try await Task.sleep(for: .milliseconds(6))
    }
    let result = try await capture.finish(now: start + 2)
    return try XCTUnwrap(result)
  }

  @MainActor private func settle(_ model: StudioModel) async throws {
    let deadline = Date().addingTimeInterval(8)
    while model.busy && Date() < deadline {
      try await Task.sleep(for: .milliseconds(10))
    }
    XCTAssertFalse(model.busy)
    XCTAssertTrue(model.warning.isEmpty, model.warning)
  }

  @MainActor func testStudioPreservesSelectionAndCutPosition() async throws {
    let take = try await recordedSample()
    let model = try await StudioModel.create(take)
    defer { model.close() }
    model.lower = 0.3
    model.upper = 1.5
    model.seek(0.7)
    model.toggleSound(.system)
    try await settle(model)
    XCTAssertEqual(model.edits.enabled, [.microphone])
    XCTAssertEqual(model.lower, 0.3)
    XCTAssertEqual(model.upper, 1.5)
    model.addMask(FilmMask(rect: Self.box))
    try await settle(model)
    XCTAssertEqual(model.lower, 0.3)
    XCTAssertEqual(model.upper, 1.5)
    model.cut(keep: true)
    try await settle(model)
    XCTAssertEqual(model.duration, 1.2, accuracy: 0.001)
    XCTAssertEqual(model.lower, 0)
    XCTAssertEqual(model.upper, model.duration)
    model.undo()
    try await settle(model)
    XCTAssertEqual(model.lower, 0.3)
    XCTAssertEqual(model.upper, 1.5)
    XCTAssertEqual(model.time, 0.7)
    XCTAssertTrue(model.canRedo)
    model.redo()
    try await settle(model)
    XCTAssertEqual(model.duration, 1.2, accuracy: 0.001)
    XCTAssertFalse(model.canRedo)
    model.undo()
    try await settle(model)
    model.undo()
    try await settle(model)
    XCTAssertTrue(model.edits.masks.isEmpty)
    XCTAssertEqual(model.edits.enabled, [.microphone])
    XCTAssertTrue(model.canRedo)
    model.toggleSound(.system)
    try await settle(model)
    XCTAssertFalse(model.canRedo)
    XCTAssertEqual(model.edits.enabled, [.microphone, .system])
    model.upper = model.lower + 0.05
    XCTAssertFalse(model.canKeep)
    XCTAssertTrue(model.canDelete)
    model.lower = 0
    model.upper = model.duration - 0.05
    XCTAssertTrue(model.canKeep)
    XCTAssertFalse(model.canDelete)
  }

  func testPostGuardsEveryNearbyFrameButExcludesDeletedGaps() throws {
    let right = Self.box.offsetBy(dx: 0.6, dy: 0)
    let path = ShieldPath(
      samples: [
        .init(time: 0, box: Self.box), .init(time: 0.491, box: right),
        .init(time: 0.493, box: Self.box), .init(time: 0.5, box: FilmMask.unit),
        .init(time: 0.8, box: right),
      ], gaps: [.init(start: 0.5, end: 0.8)])
    var edits = FilmEdits(duration: 1, audio: [])
    try edits.addTrack(path)
    XCTAssertEqual(try edits.boxes(at: 0.48, tolerance: 0.04), [FilmMask.unit])
    try edits.apply(0.5, 0.8, keep: false)
    XCTAssertTrue(edits.reviewGaps.isEmpty)
    XCTAssertEqual(try edits.boxes(at: 0.49, tolerance: 0.008), [Self.box, right])
    XCTAssertEqual(try edits.boxes(at: 0.5, tolerance: 0.03), [Self.box, right])
    XCTAssertEqual(try edits.boxes(at: 0.7, tolerance: 0.03), [right])
  }

  @MainActor func testPostCanReanchorAfterAppearanceChangeWithoutExposingPrefix() async throws {
    let take = try await recordedSample(
      missing: IndexSet(integersIn: 12..<24), jumpAt: 24, secret: 0, newColor: 255)
    let model = try await StudioModel.create(take)
    defer { model.close() }
    let fixed = FilmMask(rect: CGRect(x: 0.7, y: 0.65, width: 0.1, height: 0.1))
    model.addMask(fixed)
    try await settle(model)
    model.choose(.follow)
    model.addMask(FilmMask(rect: Self.box, follows: true))
    try await settle(model)
    let gap = try XCTUnwrap(model.nextGap)
    XCTAssertEqual(gap.start, 0.4, accuracy: 0.04)
    XCTAssertEqual(gap.end, 2, accuracy: 0.04)
    let review = try await model.reviewMix(for: gap)
    XCTAssertNotNil(review.video, "Other masks must stay active during review")
    let rect = Self.box.offsetBy(dx: 224.0 / 480, dy: 0)
    model.repair(gap, mask: FilmMask(rect: rect, follows: true), from: 0.8 - gap.start)
    try await settle(model)
    XCTAssertEqual(model.duration, 2, accuracy: 0.005)
    XCTAssertEqual(model.reviewGaps.count, 1)
    XCTAssertEqual(try XCTUnwrap(model.nextGap).end, 0.8, accuracy: 0.04)
    XCTAssertEqual(try model.edits.boxes(at: 0.6), [FilmMask.unit])
    let boxes = try model.edits.boxes(at: 1.8)
    XCTAssertTrue(boxes.contains(fixed.rect))
    XCTAssertTrue(boxes.contains { $0.width < 0.35 && $0.contains(CGPoint(x: 0.74, y: 0.25)) })
    model.undo()
    try await settle(model)
    XCTAssertEqual(try model.edits.boxes(at: 1.8), [FilmMask.unit])
  }

  func testPostTrackingSkipsDeletedFramesAndReacquiresAcrossCut() async throws {
    let take = try await recordedSample(missing: IndexSet(integersIn: 12..<24), jumpAt: 24)
    var edits = FilmEdits(duration: 2, audio: [.system, .microphone])
    try edits.apply(0.385, 0.815, keep: false)
    let path = try await ShieldPath.analyze(
      take.workspace.source, box: Self.box, spans: edits.spans
    ) { _ in }
    XCTAssertTrue(path.gaps.isEmpty, "\(path.gaps)")
    XCTAssertFalse(path.samples.contains { $0.time >= 0.385 && $0.time < 0.815 })
    try edits.addTrack(path)
    XCTAssertEqual(edits.duration, 1.57, accuracy: 0.001)
    let moved = try XCTUnwrap(edits.boxes(at: 0.39).first)
    XCTAssertTrue(moved.contains(CGPoint(x: 0.68, y: 0.25)))
    XCTAssertLessThan(moved.width, 0.35)
    let mix = try await FilmMix.make(take, edits)
    let url = take.workspace.folder.appendingPathComponent("tracked-after-cut.mp4")
    try await mix.export(to: url) { _ in }
    let exported = AVURLAsset(url: url)
    let length = try await exported.load(.duration)
    let tones = try await exported.loadTracks(withMediaType: .audio)
    XCTAssertEqual(length.seconds, 1.57, accuracy: 0.04)
    try verifyTones(exported, XCTUnwrap(tones.first), system: true)
    print("POST CUT decoded audio, duration \(length.seconds)")
  }

  @MainActor func testPostTrackingRecoversAndExportsThroughFinalGap() async throws {
    var missing = IndexSet(integersIn: 12..<24)
    missing.insert(integersIn: 48..<60)
    let take = try await recordedSample(missing: missing, jumpAt: 24, secret: 0)
    let model = try await StudioModel.create(take)
    defer { model.close() }
    model.lower = 0.17
    model.upper = 1.77
    model.choose(.follow)
    model.addMask(FilmMask(rect: Self.box, follows: true))
    try await settle(model)
    XCTAssertEqual(model.lower, 0.17)
    XCTAssertEqual(model.upper, 1.77)
    XCTAssertEqual(model.duration, 2, accuracy: 0.005)
    XCTAssertEqual(model.edits.enabled, [.microphone, .system])
    let gaps = model.reviewGaps
    XCTAssertEqual(gaps.count, 2, "\(gaps)")
    guard gaps.count == 2 else { return }
    XCTAssertEqual(gaps[0].start, 0.4, accuracy: 0.04)
    XCTAssertEqual(gaps[0].end, 0.8, accuracy: 0.04)
    XCTAssertEqual(gaps[1].start, 1.6, accuracy: 0.04)
    XCTAssertEqual(gaps[1].end, 2, accuracy: 0.005)
    XCTAssertEqual(try model.edits.boxes(at: 0.6), [FilmMask.unit])
    XCTAssertEqual(try model.edits.boxes(at: 1.91), [FilmMask.unit])
    let moved = try XCTUnwrap(model.edits.boxes(at: 1.2).first)
    XCTAssertTrue(moved.contains(CGPoint(x: 0.70, y: 0.25)))
    XCTAssertLessThan(moved.width, 0.35)
    let mix = try await FilmMix.make(take, model.edits)
    let dst = take.workspace.folder.appendingPathComponent("follow.mp4")
    try await mix.export(to: dst) { _ in }
    let asset = AVURLAsset(url: dst)
    let duration = try await asset.load(.duration)
    XCTAssertEqual(duration.seconds, 2, accuracy: 0.04)
    let sounds = try await asset.loadTracks(withMediaType: .audio)
    try verifyTones(asset, XCTUnwrap(sounds.first), system: true)
    let video = try await asset.loadTracks(withMediaType: .video)
    let reader = try AVAssetReader(asset: asset)
    let decoder = AVAssetReaderTrackOutput(
      track: try XCTUnwrap(video.first),
      outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
    reader.add(decoder)
    XCTAssertTrue(reader.startReading())
    var times = [Double]()
    while let sample = decoder.copyNextSampleBuffer(), let frame = sample.imageBuffer {
      let t = sample.presentationTimeStamp.seconds
      times.append(t)
      CVPixelBufferLockBaseAddress(frame, .readOnly)
      defer { CVPixelBufferUnlockBaseAddress(frame, .readOnly) }
      let p = CVPixelBufferGetBaseAddress(frame)!.assumingMemoryBound(to: UInt8.self)
      let row = CVPixelBufferGetBytesPerRow(frame)
      let background = p[row * 235 + 25 * 4 + 2]
      if (0.47...0.73).contains(t) || t >= 1.7 {
        XCTAssertLessThan(background, 235, "missing cover at \(t)")
      } else if t < 0.3 || (0.90...1.50).contains(t) {
        XCTAssertGreaterThan(background, 240, "unnecessary full-frame cover at \(t)")
        let x = 48 + Int((t * 30).rounded()) + (t >= 0.8 ? 200 : 0)
        XCTAssertTrue(
          (x + 2...x + 101).allSatisfy { p[row * 60 + $0 * 4 + 2] > 45 }, "unmasked at \(t)")
      }
    }
    XCTAssertEqual(reader.status, .completed)
    XCTAssertGreaterThan(times.count, 52)
    XCTAssertGreaterThan(try XCTUnwrap(times.last), 1.93)
    print("POST decoded \(times.count) frames, duration \(duration.seconds), gaps \(gaps)")
    let review = try await model.reviewMix(for: gaps[0])
    XCTAssertNil(review.mix)
    XCTAssertEqual(review.duration, 0.4, accuracy: 0.04)
    let strip = try await review.strip(count: 3)
    XCTAssertEqual(strip.count, 3)
    model.repair(gaps[0], mask: FilmMask(rect: Self.box))
    try await settle(model)
    XCTAssertEqual(model.reviewGaps.count, 1)
    XCTAssertEqual(try model.edits.boxes(at: 0.6), [Self.box])
    XCTAssertEqual(try model.edits.boxes(at: 1.9), [FilmMask.unit])
    model.undo()
    try await settle(model)
    XCTAssertEqual(model.reviewGaps.count, 2)
    model.redo()
    try await settle(model)
    model.repair(gaps[1], mask: nil)
    try await settle(model)
    XCTAssertTrue(model.reviewGaps.isEmpty)
    XCTAssertTrue(try model.edits.boxes(at: 1.9).isEmpty)
    XCTAssertEqual(model.duration, 2, accuracy: 0.005)
    XCTAssertEqual(model.edits.enabled, [.microphone, .system])
  }

  func testMovieWithTwoAudioSourcesCutAndRedaction() async throws {
    let take = try await recordedSample()
    XCTAssertEqual(take.audio.count, 2)
    XCTAssertTrue(take.warnings.isEmpty)
    let path = try await ShieldPath.analyze(take.workspace.source, box: Self.box) { _ in }
    XCTAssertTrue(path.gaps.isEmpty, "\(path.gaps)")
    XCTAssertGreaterThan(path.samples.count, 20)
    var edits = FilmEdits(duration: 2, audio: [.system, .microphone])
    try edits.apply(0.4, 1.2, keep: false)
    edits.tracks = [path]
    edits.masks = [FilmMask(rect: CGRect(x: 0.7, y: 0.68, width: 0.2, height: 0.15))]
    for i in 0...2 {
      if i == 1 { edits.enabled = [.microphone] }
      if i == 2 { edits.enabled = [] }
      let mix = try await FilmMix.make(take, edits)
      XCTAssertEqual(mix.duration, 1.2, accuracy: 0.005)
      let dst = take.workspace.folder.appendingPathComponent("test-\(i).mp4")
      try await mix.export(to: dst) { _ in }
      let asset = AVURLAsset(url: dst)
      let sounds = try await asset.loadTracks(withMediaType: .audio)
      XCTAssertEqual(sounds.count, i == 2 ? 0 : 1)
      if let audio = sounds.first { try verifyTones(asset, audio, system: i == 0) }
      if i == 0 {
        let strip = try await mix.strip(count: 14)
        XCTAssertEqual(strip.count, 14)
        let ci = CIContext()
        for image in strip {
          let frame = CIImage(cgImage: image)
          var pixel = [UInt8](repeating: 0, count: 4)
          let rect = CGRect(
            x: Int(Double(image.width) * 0.8), y: image.height / 4, width: 1, height: 1)
          ci.render(
            frame, toBitmap: &pixel, rowBytes: 4, bounds: rect, format: .RGBA8,
            colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
          XCTAssertTrue((55...240).contains(pixel[0]), "thumbnail sRGB \(pixel)")
          XCTAssertGreaterThan(pixel[2], pixel[0])
          XCTAssertEqual(pixel[3], 255)
        }
        let video = try await asset.loadTracks(withMediaType: .video)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(
          track: try XCTUnwrap(video.first),
          outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        reader.add(output)
        XCTAssertTrue(reader.startReading())
        var frames = 0
        while let sample = output.copyNextSampleBuffer(), let frame = sample.imageBuffer {
          CVPixelBufferLockBaseAddress(frame, .readOnly)
          let p = CVPixelBufferGetBaseAddress(frame)!.assumingMemoryBound(to: UInt8.self)
          let row = CVPixelBufferGetBytesPerRow(frame)
          let x = Int(edits.sourceTime(sample.presentationTimeStamp.seconds) * 30) + 48
          for i in [x + 2, x + 100] { XCTAssertTrue((65...235).contains(p[row * 60 + 4 * i + 2])) }
          XCTAssertTrue((65...235).contains(p[row * 205 + 4 * 360 + 2]))
          XCTAssertGreaterThan(p[row * 250 + 4 * 30], 220)
          CVPixelBufferUnlockBaseAddress(frame, .readOnly)
          frames += 1
        }
        XCTAssertGreaterThan(frames, 10)
        print("MOVIE decoded \(frames) masked frames after middle cut; duration \(mix.duration)")
      }
    }
  }
}
