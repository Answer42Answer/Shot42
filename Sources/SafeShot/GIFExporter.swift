import AVFoundation
import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum RecordFormat: String, CaseIterable, Identifiable, Equatable {
  case mp4
  case gif

  var id: String { rawValue }
  var label: String { self == .mp4 ? "MP4" : "GIF" }
  var symbol: String { self == .mp4 ? "film" : "sparkles.tv" }
}

enum GIFPreset: String, CaseIterable, Identifiable, Equatable {
  case standard
  case high
  case compact

  var id: String { rawValue }

  var title: String {
    switch self {
    case .standard: return tr("标准 (12 fps)", "Standard (12 fps)")
    case .high: return tr("高清 (15 fps)", "High (15 fps)")
    case .compact: return tr("小体积 (10 fps)", "Compact (10 fps)")
    }
  }

  var fps: Double {
    switch self {
    case .standard: return 12
    case .high: return 15
    case .compact: return 10
    }
  }

  var maxDimension: CGFloat {
    switch self {
    case .standard: return 960
    case .high: return 1280
    case .compact: return 640
    }
  }
}

enum GIFExporter {
  static func export(
    mix: FilmMix, preset: GIFPreset = .standard, to url: URL,
    progress: @escaping @Sendable (Double) -> Void = { _ in }
  ) async throws {
    let duration = mix.duration
    guard duration.isFinite, duration > 0 else {
      throw FilmError(tr("视频时长无效，无法导出 GIF。", "Invalid video duration for GIF export."))
    }
    let fps = preset.fps
    let frameDelay = 1.0 / fps
    let maxFrames = 900  // Cap at ~60-90s of GIF frames to avoid runaway memory/file size.
    let frameCount = max(1, min(maxFrames, Int((duration * fps).rounded(.up))))
    let actualDelay = frameCount == maxFrames ? duration / Double(frameCount) : frameDelay

    // Fast single-pass sequential decode using AVAssetReader (eliminates GOP re-seeking!)
    // plus target-resolution rendering so Core Image shades 9x-16x fewer pixels.
    let srcSize = mix.outputSize
    let scaleRatio = min(1.0, Double(preset.maxDimension) / max(1.0, Double(max(srcSize.width, srcSize.height))))
    let targetW = max(2, Int((Double(srcSize.width) * scaleRatio).rounded()) & ~1)
    let targetH = max(2, Int((Double(srcSize.height) * scaleRatio).rounded()) & ~1)
    let targetSize = CGSize(width: targetW, height: targetH)

    guard
      let destination = CGImageDestinationCreateWithURL(
        url as CFURL, UTType.gif.identifier as CFString, frameCount, nil)
    else {
      throw FilmError(tr("无法创建 GIF 文件。", "Could not create GIF destination."))
    }
    let fileProperties: [CFString: Any] = [
      kCGImagePropertyGIFDictionary: [
        kCGImagePropertyGIFLoopCount: 0,
        kCGImagePropertyGIFHasGlobalColorMap: false,
      ]
    ]
    CGImageDestinationSetProperties(destination, fileProperties as CFDictionary)
    let frameProperties: [CFString: Any] = [
      kCGImagePropertyGIFDictionary: [
        kCGImagePropertyGIFUnclampedDelayTime: actualDelay,
        kCGImagePropertyGIFDelayTime: actualDelay,
      ]
    ]

    let written = try exportWithAssetReader(
      mix: mix, targetSize: targetSize, frameCount: frameCount, actualDelay: actualDelay,
      destination: destination, frameProperties: frameProperties as CFDictionary, progress: progress)

    if !written {
      // Fallback for edge-case single-frame or unusual compositions
      let generator = AVAssetImageGenerator(asset: mix.composition)
      generator.videoComposition = mix.video
      generator.appliesPreferredTrackTransform = true
      generator.requestedTimeToleranceBefore = CMTime(seconds: actualDelay * 0.45, preferredTimescale: 600)
      generator.requestedTimeToleranceAfter = CMTime(seconds: actualDelay * 0.45, preferredTimescale: 600)
      generator.maximumSize = CGSize(width: preset.maxDimension, height: preset.maxDimension)
      for index in 0..<frameCount {
        try Task.checkCancellation()
        let t = min(max(0, duration - 0.002), Double(index) * actualDelay)
        let cgImage: CGImage
        do {
          cgImage = try await generator.image(at: filmTime(t)).image
        } catch {
          if index == 0 {
            throw FilmError(tr("无法读取视频帧以生成 GIF。", "Could not decode frames for GIF export."))
          }
          break
        }
        CGImageDestinationAddImage(destination, cgImage, frameProperties as CFDictionary)
        progress(Double(index + 1) / Double(frameCount))
      }
    }

    try Task.checkCancellation()
    guard CGImageDestinationFinalize(destination) else {
      throw FilmError(tr("GIF 编码失败。", "GIF encoding failed."))
    }
    let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
    let fileSize = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
    guard fileSize > 64 else {
      throw FilmError(tr("生成的 GIF 文件无效。", "Generated GIF file is empty."))
    }
    progress(1)
  }

  private static func exportWithAssetReader(
    mix: FilmMix, targetSize: CGSize, frameCount: Int, actualDelay: Double,
    destination: CGImageDestination, frameProperties: CFDictionary,
    progress: @escaping @Sendable (Double) -> Void
  ) throws -> Bool {
    guard let videoTrack = mix.composition.tracks(withMediaType: .video).first,
      let reader = try? AVAssetReader(asset: mix.composition)
    else { return false }

    let outputSettings: [String: Any] = [
      kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
      kCVPixelBufferWidthKey as String: Int(targetSize.width),
      kCVPixelBufferHeightKey as String: Int(targetSize.height),
    ]
    let readerOutput: AVAssetReaderOutput
    if let vc = mix.video {
      let compOut = AVAssetReaderVideoCompositionOutput(
        videoTracks: [videoTrack], videoSettings: outputSettings)
      compOut.videoComposition = vc
      compOut.alwaysCopiesSampleData = false
      readerOutput = compOut
    } else {
      let trackOut = AVAssetReaderTrackOutput(track: videoTrack, outputSettings: outputSettings)
      trackOut.alwaysCopiesSampleData = false
      readerOutput = trackOut
    }
    guard reader.canAdd(readerOutput) else { return false }
    reader.add(readerOutput)
    guard reader.startReading() else { return false }
    defer { if reader.status == .reading { reader.cancelReading() } }

    let ciCtx = ImageBackgroundRenderer.sharedCIContext
    let targetRect = CGRect(origin: .zero, size: targetSize)
    var nextIndex = 0
    var lastCG: CGImage?
    var addedAny = false

    func makeCG(from sample: CMSampleBuffer) -> CGImage? {
      guard let pb = CMSampleBufferGetImageBuffer(sample) else { return nil }
      let ci = CIImage(cvPixelBuffer: pb)
      let ext = ci.extent
      guard !ext.isEmpty else { return nil }
      let sx = targetSize.width / ext.width
      let sy = targetSize.height / ext.height
      let placed =
        (abs(sx - 1) < 0.005 && abs(sy - 1) < 0.005 && ext.origin == .zero)
        ? ci
        : ci.transformed(by: CGAffineTransform(a: sx, b: 0, c: 0, d: sy, tx: -ext.minX * sx, ty: -ext.minY * sy))
          .cropped(to: targetRect)
      return ciCtx.createCGImage(placed, from: targetRect)
    }

    while nextIndex < frameCount, let sample = readerOutput.copyNextSampleBuffer() {
      try Task.checkCancellation()
      let pts = sample.presentationTimeStamp.seconds
      guard pts.isFinite else { continue }
      let targetTime = Double(nextIndex) * actualDelay
      if pts + 0.001 < targetTime {
        // Retain closest frame in case the stream ends before targetTime
        if nextIndex == 0 || targetTime - pts < actualDelay {
          lastCG = makeCG(from: sample)
        }
        continue
      }
      guard let cg = makeCG(from: sample) else { continue }
      lastCG = cg
      // Emit all target frame slots covered up to this timestamp (handles static screen intervals cleanly)
      while nextIndex < frameCount && Double(nextIndex) * actualDelay <= pts + actualDelay * 0.5 {
        CGImageDestinationAddImage(destination, cg, frameProperties)
        addedAny = true
        nextIndex += 1
        progress(Double(nextIndex) / Double(frameCount))
      }
    }
    if addedAny, let lastCG {
      while nextIndex < frameCount {
        CGImageDestinationAddImage(destination, lastCG, frameProperties)
        nextIndex += 1
        progress(Double(nextIndex) / Double(frameCount))
      }
    }
    return addedAny
  }
}
