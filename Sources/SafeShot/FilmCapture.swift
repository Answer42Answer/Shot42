import AVFoundation
import AppKit
import ScreenCaptureKit
import os

enum SoundSource: String, CaseIterable, Identifiable {
  case system, microphone
  var id: String { rawValue }
  var title: String { self == .system ? tr("系统声音", "System audio") : tr("麦克风", "Microphone") }
  var symbol: String { self == .system ? "speaker.wave.2.fill" : "mic.fill" }
}
struct RecordOptions {
  var mic = false
  var system = false
  var cursor = true
  var studioCursor = false
  var camera = false
  var cameraDeviceID: String? = nil
  var captureKeys = false
  var countdown = 3
  var fps = 30
  var format: RecordFormat = .mp4
  var gifPreset: GIFPreset = .standard
  var micDeviceID: String? = nil
  var masks: [FilmMask] = []
  var sounds: [SoundSource] { SoundSource.allCases.filter { $0 == .system ? system : mic } }
}
struct CaptureTarget {
  let screen: NSScreen
  let filter: SCContentFilter
  let area: CGRect?
  let pixels: CGSize
  let name: String
  let audioFilter: SCContentFilter
  var width: Int { Int(pixels.width) }
  var height: Int { Int(pixels.height) }
  static func dimensions(_ size: CGSize, scale: CGFloat) throws -> CGSize {
    guard size.width >= 32, size.height >= 32, size.width.isFinite, size.height.isFinite, scale > 0
    else {
      throw FilmError(tr("录制区域太小，请重新选择。", "The recording area is too small. Select a larger area."))
    }
    let ratio = min(
      scale, 3840 / max(size.width, size.height), sqrt(8_294_400 / (size.width * size.height)))
    let w = floor(size.width * ratio / 2) * 2
    let h = floor(size.height * ratio / 2) * 2
    guard min(w, h) >= 32 else { throw FilmError(tr("录屏长宽比超出范围。", "Unsupported aspect ratio.")) }
    return CGSize(width: w, height: h)
  }
  func configuration(_ options: RecordOptions) -> SCStreamConfiguration {
    let c = SCStreamConfiguration()
    c.width = width
    c.height = height
    c.pixelFormat = kCVPixelFormatType_32BGRA
    c.colorSpaceName = CGColorSpace.sRGB
    c.minimumFrameInterval = CMTime(value: 1, timescale: Int32(options.fps))
    c.showsCursor = options.cursor && !options.studioCursor
    c.queueDepth = 5
    c.ignoreShadowsSingleWindow = true
    c.preservesAspectRatio = true
    c.scalesToFit = true
    if let area { c.sourceRect = area }
    c.capturesAudio = options.system && area != nil
    c.excludesCurrentProcessAudio = true
    c.sampleRate = 48000
    c.channelCount = 2
    if #available(macOS 15, *) {
      c.captureMicrophone = options.mic
      if let micID = options.micDeviceID, !micID.isEmpty {
        c.microphoneCaptureDeviceID = micID
      }
    }
    return c
  }
  // Query after the setup panels are visible, including after adjusting the crop.
  // Both the reference frame and the recording must exclude our own controls.
  @MainActor func excludingControls() async throws -> CaptureTarget {
    let content = try await SCShareableContent.excludingDesktopWindows(
      true, onScreenWindowsOnly: false)
    try Task.checkCancellation()
    guard
      content.applications.contains(where: {
        $0.processID == ProcessInfo.processInfo.processIdentifier
      })
    else { throw FilmError(tr("无法从画面排除录制控件，请重试。", "Could not hide the recording controls. Try again.")) }
    let display = try DisplayShot(screen, content: content)
    return CaptureTarget(
      screen: screen, filter: area == nil ? filter : display.filter,
      area: area, pixels: pixels, name: name, audioFilter: display.filter)
  }

  @MainActor func maskPoster() async throws -> CGImage {
    let current = try await excludingControls()
    let config = configuration(RecordOptions(cursor: false))
    let img = try await SCScreenshotManager.captureImage(
      contentFilter: current.filter, configuration: config)
    guard img.width == width && img.height == height else { throw ShotError.lost }
    return img
  }
}

struct FilmAudio {
  let kind: SoundSource
  let url: URL
  let offset: Double
}
struct FilmTake {
  let workspace: MovieWorkspace
  let audio: [FilmAudio]
  let warnings: [String]
  let fps: Int
  let shields: Int
  var events: RecordingEvents? = nil
  var cameraURL: URL? = nil

  /// Import an external `.mp4` or `.mov` file into an isolated `MovieWorkspace`
  /// so it can be edited in `StudioView` without modifying the original file.
  static func importExternal(_ url: URL) async throws -> FilmTake {
    let ext = url.pathExtension.lowercased()
    let safeExt = (ext == "mp4" || ext == "m4v" || ext == "mov") ? ext : "mov"
    let workspace = try MovieWorkspace(sourceName: "import.\(safeExt)")
    try FileManager.default.copyItem(at: url, to: workspace.source)
    let asset = AVURLAsset(url: workspace.source)
    guard let videoTrack = try await asset.loadTracks(withMediaType: .video).first else {
      throw FilmError(tr("无法读取视频画面，请确认文件格式为 MP4 或 MOV。", "Could not read video frames. Make sure the file is MP4 or MOV."))
    }
    let duration = try await videoTrack.load(.timeRange).duration.seconds
    guard duration.isFinite, duration >= 0.1 else {
      throw FilmError(tr("视频时长过短，无法编辑。", "Video is too short to edit."))
    }
    let nominal = try await videoTrack.load(.nominalFrameRate)
    let fps = max(15, min(120, Int(nominal.rounded())))
    let audioTracks = try await asset.loadTracks(withMediaType: .audio)
    let audio: [FilmAudio] =
      audioTracks.isEmpty ? [] : [FilmAudio(kind: .system, url: workspace.source, offset: 0)]
    return FilmTake(workspace: workspace, audio: audio, warnings: [], fps: fps, shields: 0)
  }
}
func filmTime(_ seconds: Double) -> CMTime { CMTime(seconds: seconds, preferredTimescale: 60000) }
func hostSeconds() -> Double { CMClockGetTime(CMClockGetHostTimeClock()).seconds }

struct FilmClock {
  private(set) var start: Double?
  private(set) var pausedAt: Double?
  private(set) var lastResume: Double?
  private var skipped: Double = 0
  mutating func begin(at t: Double) { if start == nil { start = t } }
  mutating func setPaused(_ pause: Bool, at t: Double) {
    guard start != nil else { return }
    if pause && pausedAt == nil { pausedAt = t }
    if !pause, let p = pausedAt {
      skipped += max(0, t - p)
      pausedAt = nil
      lastResume = t
    }
  }
  func timestamp(_ t: Double) -> Double? {
    guard let start, pausedAt == nil, t >= (lastResume ?? start), t.isFinite else { return nil }
    return max(0, t - start - skipped)
  }
  func elapsed(_ now: Double) -> Double {
    guard let start else { return 0 }
    return max(0, (pausedAt ?? now) - start - skipped)
  }
}

private final class AudioSink {
  let info: FilmAudio
  let writer: AVAssetWriter
  let input: AVAssetWriterInput
  var last = -Double.infinity
  init(kind: SoundSource, folder: URL, start: Double, sample: CMSampleBuffer) throws {
    let file = folder.appendingPathComponent(kind.rawValue + ".m4a")
    info = FilmAudio(kind: kind, url: file, offset: start)
    writer = try AVAssetWriter(outputURL: file, fileType: .m4a)
    guard let format = sample.formatDescription,
      let desc = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee
    else { throw FilmError(tr("无效音频格式。", "Invalid audio format.")) }
    let channels = min(2, max(1, Int(desc.mChannelsPerFrame)))
    input = AVAssetWriterInput(
      mediaType: .audio,
      outputSettings: [
        AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48000,
        AVNumberOfChannelsKey: channels,
        AVEncoderBitRateKey: channels * 96000,
      ], sourceFormatHint: format)
    input.expectsMediaDataInRealTime = true
    guard writer.canAdd(input) else { throw FilmError(tr("无法添加音轨。", "Could not add audio track.")) }
    writer.add(input)
    guard writer.startWriting() else { throw writer.error ?? FilmError(tr("音频编码器未就绪。", "Audio encoder is not ready.")) }
    writer.startSession(atSourceTime: .zero)
  }
  func append(_ sample: CMSampleBuffer, time: Double) throws {
    let t = time - info.offset
    guard t >= 0, t > last, input.isReadyForMoreMediaData else { return }
    var timing = CMSampleTimingInfo()
    guard CMSampleBufferGetSampleTimingInfo(sample, at: 0, timingInfoOut: &timing) == noErr else {
      throw FilmError(tr("声音时间戳无效。", "Invalid audio timestamp."))
    }
    timing.presentationTimeStamp = filmTime(t)
    timing.decodeTimeStamp = .invalid
    var result: CMSampleBuffer?
    guard
      CMSampleBufferCreateCopyWithNewTiming(
        allocator: kCFAllocatorDefault, sampleBuffer: sample, sampleTimingEntryCount: 1,
        sampleTimingArray: &timing, sampleBufferOut: &result) == noErr, let result,
      input.append(result)
    else { throw writer.error ?? FilmError(tr("音轨写入失败。", "Could not write audio track.")) }
    last = t
  }
}

final class FilmCapture: NSObject, SCStreamOutput, SCStreamDelegate,
  AVCaptureAudioDataOutputSampleBufferDelegate
{
  let workspace: MovieWorkspace
  let options: RecordOptions
  private let queue = DispatchQueue(label: "studio.safeshot.capture", qos: .userInitiated)
  private let writer: AVAssetWriter
  private let input: AVAssetWriterInput
  private let adaptor: AVAssetWriterInputPixelBufferAdaptor
  private let guardLayer: VideoGuard
  private var streams: [SCStream] = []
  private var legacy: AVCaptureSession?
  private var audio = [SoundSource: AudioSink]()
  private let clockLock = OSAllocatedUnfairLock(initialState: FilmClock())
  private var lastFrame: CVPixelBuffer?
  private var lastTime = -1.0
  private var failure: Error?
  private var ended = false
  private var warnings = [String]()
  private var disabled = Set<SoundSource>()
  private let dimensions: CGSize
  var onInterruption: ((String) -> Void)?
  var onFirstFrame: (() -> Void)?
  var onTrackingHold: ((Bool) -> Void)?
  private var holdStart: Double?
  private var recoveredGaps = 0
  var onAudio: ((SoundSource) -> Void)?
  var onAudioLevel: ((SoundSource, Double) -> Void)?

  init(size: CGSize, options: RecordOptions, reference: CGImage?) throws {
    self.options = options
    dimensions = size
    workspace = try MovieWorkspace()
    guardLayer = try VideoGuard(options.masks, reference: reference)
    writer = try AVAssetWriter(outputURL: workspace.source, fileType: .mov)
    let w = Int(size.width)
    let h = Int(size.height)
    let props: [String: Any] = [
      AVVideoAverageBitRateKey: min(50_000_000, max(1_500_000, w * h * options.fps / 5)),
      AVVideoMaxKeyFrameIntervalKey: options.fps * 2, AVVideoAllowFrameReorderingKey: false,
      AVVideoExpectedSourceFrameRateKey: options.fps,
      AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
    ]
    input = AVAssetWriterInput(
      mediaType: .video,
      outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: w, AVVideoHeightKey: h,
        AVVideoCompressionPropertiesKey: props,
      ])
    input.expectsMediaDataInRealTime = true
    adaptor = AVAssetWriterInputPixelBufferAdaptor(
      assetWriterInput: input,
      sourcePixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        kCVPixelBufferWidthKey as String: w, kCVPixelBufferHeightKey as String: h,
        kCVPixelBufferIOSurfacePropertiesKey as String: [:],
      ])
    super.init()
    guard writer.canAdd(input) else { throw FilmError(tr("当前画面不支持视频编码。", "Video encoding is unavailable for this content.")) }
    writer.add(input)
    guard writer.startWriting() else { throw writer.error ?? FilmError(tr("无法开始写入视频。", "Could not start writing video.")) }
    writer.startSession(atSourceTime: .zero)
  }

  func start(target: CaptureTarget) async throws {
    let config = target.configuration(options)
    let main = SCStream(filter: target.filter, configuration: config, delegate: self)
    try main.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
    if config.capturesAudio {
      try main.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue)
    }
    if options.mic {
      if #available(macOS 15, *) {
        try main.addStreamOutput(self, type: .microphone, sampleHandlerQueue: queue)
      } else {
        guard let device = AudioInputDevice.resolve(uniqueID: options.micDeviceID) else {
          throw FilmError(tr("未找到麦克风。", "Microphone not found."))
        }
        let session = AVCaptureSession()
        let output = AVCaptureAudioDataOutput()
        let deviceInput = try AVCaptureDeviceInput(device: device)
        guard session.canAddInput(deviceInput) else { throw FilmError(tr("麦克风不可用。", "Microphone unavailable.")) }
        session.addInput(deviceInput)
        guard session.canAddOutput(output) else { throw FilmError(tr("无法添加麦克风。", "Could not add microphone.")) }
        output.setSampleBufferDelegate(self, queue: queue)
        session.addOutput(output)
        legacy = session
      }
    }
    // An independent-window filter restricts audio to its owning app.
    // Use the selected screen's audio-only stream for system-wide sound.
    if options.system && target.area == nil {
      let c = SCStreamConfiguration()
      c.width = 64
      c.height = 64
      c.minimumFrameInterval = CMTime(value: 1, timescale: 1)
      c.capturesAudio = true
      c.excludesCurrentProcessAudio = true
      c.sampleRate = 48000
      c.channelCount = 2
      let sound = SCStream(filter: target.audioFilter, configuration: c, delegate: self)
      try sound.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue)
      streams.append(sound)
    }
    streams.append(main)
    do {
      legacy?.startRunning()
      for stream in streams { try await stream.startCapture() }
    } catch {
      await shutDown()
      throw error
    }
  }

  func stream(_ stream: SCStream, didStopWithError error: Error) {
    queue.async { [weak self] in self?.interrupt(tr("录制意外中断，已保留可用片段。", "Recording interrupted. Available footage was kept.")) }
  }
  private func interrupt(_ text: String) {
    guard !ended, failure == nil else { return }
    failure = FilmError(text)
    onInterruption?(text)
  }
  func stream(
    _ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType
  ) {
    guard sample.isValid, sample.dataReadiness == .ready, !ended, failure == nil else { return }
    if type == .screen {
      if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)
        as? [[SCStreamFrameInfo: Any]],
        let raw = attachments.first?[.status] as? Int, let status = SCFrameStatus(rawValue: raw),
        status != .complete
      {
        if status == .stopped || status == .suspended || status == .blank {
          interrupt(tr("画面暂不可用，录制已停止。", "Image unavailable. Recording stopped."))
        }
        return
      }
      guard let image = sample.imageBuffer else { return }
      do { try push(image, hostTime: sample.presentationTimeStamp.seconds) } catch {
        interrupt(error.localizedDescription)
      }
    } else if type == .audio {
      consumeAudio(sample, kind: .system)
    } else if #available(macOS 15, *), type == .microphone {
      consumeAudio(sample, kind: .microphone)
    }
  }
  func captureOutput(
    _ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer,
    from connection: AVCaptureConnection
  ) {
    consumeAudio(sampleBuffer, kind: .microphone)
  }
  func consumeAudio(_ sample: CMSampleBuffer, kind: SoundSource) {
    guard !ended, failure == nil, options.sounds.contains(kind), !disabled.contains(kind) else {
      return
    }
    let pts = sample.presentationTimeStamp.seconds
    let now = hostSeconds()
    let stamp = abs(pts - now) < 10 ? pts : now - max(0, sample.duration.seconds)
    guard let time = clockLock.withLock({ $0.timestamp(stamp) }) else { return }
    do {
      if audio[kind] == nil {
        audio[kind] = try AudioSink(
          kind: kind, folder: workspace.folder, start: time, sample: sample)
        onAudio?(kind)
      }
      try audio[kind]?.append(sample, time: time)
      if let onAudioLevel {
        onAudioLevel(kind, AudioInputMonitor.rmsLevel(of: sample))
      }
    } catch {
      disabled.insert(kind)
      warnings.append(kind.title + tr("录制异常，请检查音轨。", "Recording error. Check the audio tracks."))
      interrupt(kind.title + tr("中断，已停止录制。", " interrupted. Recording stopped."))
    }
  }
  func push(_ image: CVPixelBuffer, hostTime: Double) throws {
    let isPaused = clockLock.withLock { $0.pausedAt != nil }
    guard !ended, failure == nil, hostTime.isFinite, !isPaused else { return }
    guard writer.status == .writing else { throw writer.error ?? FilmError(tr("录制已中断。", "Recording interrupted.")) }
    guard input.isReadyForMoreMediaData else { return }
    guard CVPixelBufferGetWidth(image) == Int(dimensions.width),
      CVPixelBufferGetHeight(image) == Int(dimensions.height)
    else { throw FilmError(tr("画面大小改变，录制已停止。", "Frame size changed. Recording stopped.")) }
    // The first verified frame establishes the recording clock for video and audio.
    let computedTime: Double? = clockLock.withLock { c in
      c.start == nil ? 0 : c.timestamp(hostTime)
    }
    guard let time = computedTime, time > lastTime + 0.0001 else { return }
    var frame = image
    if !options.masks.isEmpty {
      var next: CVPixelBuffer?
      guard let pool = adaptor.pixelBufferPool,
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &next) == kCVReturnSuccess, let next
      else { throw FilmError(tr("遮挡缓存不足，录制已停止。", "Insufficient redaction buffer. Recording stopped.")) }
      do {
        try guardLayer.render(image, into: next)
      } catch TrackingIssue.unconfirmed {
        // Leave the previous verified sample on screen. Its duration runs to
        // the next verified PTS. Never append the raw buffer or a black frame.
        if holdStart == nil {
          holdStart = time
          onTrackingHold?(true)
        }
        return
      }
      frame = next
    }
    guard adaptor.append(frame, withPresentationTime: filmTime(time)) else {
      throw writer.error ?? FilmError(tr("写入画面失败。", "Could not write video frame."))
    }
    if holdStart != nil {
      if lastFrame != nil { recoveredGaps += 1 }
      holdStart = nil
      onTrackingHold?(false)
    }
    if lastFrame == nil {
      clockLock.withLock { $0.begin(at: hostTime) }
      onFirstFrame?()
    }
    lastFrame = frame
    lastTime = time
  }
  func pause(_ value: Bool) {
    let t = hostSeconds()
    clockLock.withLock { $0.setPaused(value, at: t) }
  }
  func currentRecordingTime(at hostTime: Double = hostSeconds()) -> Double? {
    clockLock.withLock { $0.timestamp(hostTime) }
  }
  private func shutDown() async {
    for stream in streams { try? await stream.stopCapture() }
    streams.removeAll()
    legacy?.stopRunning()
    legacy = nil
  }
  func finish(discard: Bool = false, now: Double = hostSeconds()) async throws -> FilmTake? {
    let end: Double = queue.sync {
      ended = true
      return clockLock.withLock { $0.elapsed(now) }
    }
    await shutDown()
    if discard || lastFrame == nil {
      writer.cancelWriting()
      for sink in audio.values { sink.writer.cancelWriting() }
      if discard { return nil }
      if holdStart != nil {
        throw FilmError(tr("第一帧未能定位追踪目标，未录制。请重新框选特征明显的区域，或使用固定打码。", "Target missing in the first frame. Recording did not start. Select a distinctive area or use a fixed mask."))
      }
      throw failure ?? FilmError(tr("没有收到有效画面，请检查窗口是否仍可见。", "No frames received. Check that the window is still visible."))
    }
    if recoveredGaps > 0 {
      warnings.append(tr("追踪恢复了 \(recoveredGaps) 次。重新定位期间画面停留在上一帧，请检查成片和声音。", "Tracking recovered \(recoveredGaps) times. The image froze while searching. Check video and audio."))
    }
    if holdStart != nil {
      warnings.append(tr("停止时追踪目标仍不可见，已裁去末尾未确认的部分。", "Tracking was lost at the end. The unverified tail was trimmed."))
    }
    let finalTime = holdStart ?? max(lastTime + 1 / Double(options.fps), end)
    if let lastFrame, finalTime - lastTime > 0.10, input.isReadyForMoreMediaData {
      _ = adaptor.append(
        lastFrame, withPresentationTime: filmTime(finalTime - 1 / Double(options.fps)))
    }
    lastFrame = nil
    writer.endSession(atSourceTime: filmTime(finalTime))
    input.markAsFinished()
    await writer.finishWriting()
    guard writer.status == .completed else { throw writer.error ?? FilmError(tr("视频写入失败。", "Could not write video.")) }
    var tracks = [FilmAudio]()
    for kind in options.sounds {
      if let sink = audio[kind] {
        sink.input.markAsFinished()
        await sink.writer.finishWriting()
        if sink.writer.status == .completed && sink.last >= 0 {
          tracks.append(sink.info)
          continue
        }
      }
      warnings.append(tr("没有收到", "No input from ") + kind.title + tr("，请检查音频设备和权限。", ". Check audio devices and permissions."))
    }
    if let failure { warnings.append(failure.localizedDescription) }
    return FilmTake(
      workspace: workspace, audio: tracks, warnings: warnings, fps: options.fps,
      shields: options.masks.count)
  }
}
