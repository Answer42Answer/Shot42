import AVFoundation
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

    let generator = AVAssetImageGenerator(asset: mix.composition)
    generator.videoComposition = mix.video
    generator.appliesPreferredTrackTransform = true
    generator.requestedTimeToleranceBefore = .zero
    generator.requestedTimeToleranceAfter = .zero
    generator.maximumSize = CGSize(width: preset.maxDimension, height: preset.maxDimension)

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
}
