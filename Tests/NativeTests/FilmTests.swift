import AVFoundation
import XCTest

@testable import SafeShot

final class FilmTests: XCTestCase {
  static func buffer(x: Int = 48, secret: UInt8 = 100, show: Bool = true) throws -> CVPixelBuffer {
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
          let p = data + y * row + (x + i) * 4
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
        XCTAssertLessThan(ptr[y * row + 4 * x + 2], 55)
        XCTAssertEqual(ptr[y * row + 4 * x + 3], 255)
      }
    }
    XCTAssertEqual(ptr[220 * row + 4 * 100], 255)
    XCTAssertThrowsError(try VideoGuard([FilmMask(rect: .zero)], reference: nil))
  }
  func testTrackerStopsWhenObjectDisappears() throws {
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
      XCTAssertLessThan(p[row * 60 + 4 * (150 + 3 * i) + 2], 55)
      XCTAssertEqual(p[row * 200], 255)
      CVPixelBufferUnlockBaseAddress(out, .readOnly)
    }
    try filter.render(Self.buffer(show: false), into: out)
    XCTAssertTrue(filter.blocked)
    try filter.render(Self.buffer(), into: out)
    XCTAssertTrue(filter.blocked)
    CVPixelBufferLockBaseAddress(out, .readOnly)
    let p = CVPixelBufferGetBaseAddress(out)!.assumingMemoryBound(to: UInt8.self)
    XCTAssertEqual(p[120 * CVPixelBufferGetBytesPerRow(out) + 400], 0)
    CVPixelBufferUnlockBaseAddress(out, .readOnly)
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
  func testMovieWithTwoAudioSourcesCutAndRedaction() async throws {
    let capture = try FilmCapture(
      size: CGSize(width: 480, height: 270), options: RecordOptions(mic: true, system: true),
      reference: nil)
    let start = hostSeconds() - 2
    for i in 0..<60 {
      let t = start + Double(i) / 30
      try capture.push(Self.buffer(x: 48 + i), hostTime: t)
      capture.consumeAudio(try Self.sample(t, frequency: 440), kind: .microphone)
      capture.consumeAudio(try Self.sample(t, frequency: 660), kind: .system)
      try await Task.sleep(for: .milliseconds(6))
    }
    let result = try await capture.finish(now: start + 2)
    let take = try XCTUnwrap(result)
    XCTAssertEqual(take.audio.count, 2)
    XCTAssertTrue(take.warnings.isEmpty)
    let path = try await ShieldPath.analyze(take.workspace.source, box: Self.box) { _ in }
    XCTAssertNil(path.lostAt)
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
      if i == 0 {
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
          for i in [x + 2, x + 100] { XCTAssertLessThan(p[row * 60 + 4 * i + 2], 60) }
          XCTAssertLessThan(p[row * 205 + 4 * 360 + 2], 60)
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
