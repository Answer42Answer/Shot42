import AVFoundation
import AppKit
import Vision

struct FilmError: LocalizedError {
  let message: String
  init(_ message: String) { self.message = message }
  var errorDescription: String? { message }
}

// All UI rectangles have a normalized, top-left origin. Convert only at
// the boundary with Vision/Core Image, which use a bottom-left origin.
struct FilmMask: Equatable, Identifiable {
  let id = UUID()
  let rect: CGRect
  var follows = false
  static let unit = CGRect(x: 0, y: 0, width: 1, height: 1)
  static func flip(_ r: CGRect) -> CGRect {
    CGRect(x: r.minX, y: 1 - r.maxY, width: r.width, height: r.height)
  }
  var valid: Bool {
    !rect.isEmpty && !rect.isInfinite && Self.unit.contains(rect)
      && rect.width > 0 && rect.height > 0
  }
  // Pixel-aligned overscan, including a guard band for chroma subsampling.
  static func pixels(_ r: CGRect, in extent: CGRect, padding: CGFloat = 8) throws -> CGRect {
    guard !r.isEmpty, unit.contains(r), extent.width > 0, extent.height > 0,
      padding.isFinite, padding >= 0
    else { throw FilmError("遮挡位置无效，已停止处理。") }
    let box = flip(r).applying(.init(scaleX: extent.width, y: extent.height))
      .offsetBy(dx: extent.minX, dy: extent.minY).insetBy(dx: -padding, dy: -padding)
      .integral.intersection(extent)
    guard !box.isEmpty else { throw FilmError("无法生成遮挡区域。") }
    return box
  }
  // A stable opaque tile, generated independently of the recorded content.
  // Anchoring it to the frame avoids flicker as the tracking bounds change.
  static let tile: CGImage? = {
    guard let bitmap = try? Raster(240, 240) else { return nil }
    let mask = Mask(mode: .pixel, step: 12, pad: 0, light: false, seed: 121, palette: .graphite)
    do {
      try bitmap.cover(
        CGRect(x: 0, y: 0, width: 240, height: 240), mask,
        tones: MaskTones(low: 0x596678, mid: 0x96A5B8, high: 0xD5DFEC))
      return try bitmap.image()
    } catch { return nil }
  }()
  private static let texture: CIImage = {
    if let tile { return CIImage(cgImage: tile).applyingFilter("CIAffineTile") }
    return CIImage(color: CIColor(red: 0.48, green: 0.54, blue: 0.63, alpha: 1))
  }()

  static func cover(_ image: CIImage, boxes: [CGRect]) throws -> CIImage {
    var result = image
    for rect in boxes {
      let area = try pixels(rect, in: image.extent)
      result = texture.cropped(to: area).composited(over: result)
    }
    return result.cropped(to: image.extent)
  }
}

// A stopped tracker never attempts automatic reacquisition. A high Vision
// confidence alone is not enough to follow identical neighbouring cells.
final class FilmTracker {
  private let sequence = VNSequenceRequestHandler()
  private let context: CIContext
  private var request: VNTrackObjectRequest
  private var previous: CGRect
  private let original: CGRect
  private var velocity = CGPoint.zero
  private var reference = [Int]()
  private(set) var lost = false
  private var contrast = 0

  init(box: CGRect, referenceImage: CGImage, context: CIContext) throws {
    guard FilmMask(rect: box).valid else { throw FilmError("追踪框无效。") }
    self.context = context
    previous = box
    original = box
    request = VNTrackObjectRequest(
      detectedObjectObservation: VNDetectedObjectObservation(boundingBox: FilmMask.flip(box)))
    request.trackingLevel = .accurate
    reference = try signature(CIImage(cgImage: referenceImage), box)
    let mean = reference.reduce(0, +) / reference.count
    contrast = reference.reduce(0) { $0 + abs($1 - mean) }
    guard (reference.max() ?? 0) - (reference.min() ?? 0) >= 28 else {
      throw FilmError("追踪目标缺少明显特征，请扩大选框或改用固定遮挡。")
    }
    try sequence.perform([request], on: referenceImage)
    if let first = request.results?.first as? VNDetectedObjectObservation {
      request.inputObservation = first
    }
  }

  private func signature(_ image: CIImage, _ box: CGRect) throws -> [Int] {
    let r = try FilmMask.pixels(box, in: image.extent, padding: 0)
    let t = image.cropped(to: r).transformed(by: .init(translationX: -r.minX, y: -r.minY))
      .transformed(by: .init(scaleX: 24 / r.width, y: 16 / r.height))
    var bytes = [UInt8](repeating: 0, count: 24 * 16 * 4)
    bytes.withUnsafeMutableBytes {
      context.render(
        t, toBitmap: $0.baseAddress!, rowBytes: 96,
        bounds: CGRect(x: 0, y: 0, width: 24, height: 16), format: .RGBA8,
        colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
    }
    return stride(from: 0, to: bytes.count, by: 4).map { i in
      let r = Int(bytes[i])
      let g = Int(bytes[i + 1])
      let b = Int(bytes[i + 2])
      return (r + g * 2 + b) / 4
    }
  }
  private func matches(_ image: CIImage, _ box: CGRect, precise: Bool) throws -> Bool {
    guard FilmMask(rect: box).valid else { return false }
    let values = try signature(image, box)
    let difference = zip(reference, values).reduce(0) { $0 + abs($1.0 - $1.1) }
    // Keep flat areas from matching a mostly white field after the text has gone.
    let variation = (values.max() ?? 0) - (values.min() ?? 0)
    guard variation >= 20 else { return false }
    if precise { return difference <= min(reference.count * 6, contrast / 4) }
    return difference <= min(reference.count * 32, max(reference.count * 4, contrast))
  }

  func next(_ buffer: CVPixelBuffer) -> CGRect? {
    guard !lost else { return nil }
    lost = true
    let frame = CIImage(cvPixelBuffer: buffer)
    do {
      // Screen content often stays still for minutes. In particular, a screenshot
      // followed by an identical stream frame need not produce a Vision motion result.
      if try matches(frame, previous, precise: true) {
        lost = false
        return previous.insetBy(dx: -original.width * 0.12, dy: -original.height * 0.15)
          .intersection(FilmMask.unit)
      }
      try sequence.perform([request], on: buffer)
      guard let result = request.results?.first as? VNDetectedObjectObservation,
        result.confidence >= 0.65
      else { return nil }
      let next = FilmMask.flip(result.boundingBox)
      guard FilmMask(rect: next).valid,
        (0.72...1.4).contains(next.width / original.width),
        (0.72...1.4).contains(next.height / original.height),
        abs(next.midX - previous.midX) <= max(0.045, previous.width * 0.85),
        abs(next.midY - previous.midY) <= max(0.045, previous.height * 0.85)
      else { return nil }
      let predicted = CGRect(
        x: next.midX + velocity.x - original.width / 2,
        y: next.midY + velocity.y - original.height / 2, width: original.width,
        height: original.height)
      let span = previous.union(next).insetBy(
        dx: -original.width * 0.12, dy: -original.height * 0.15)
      guard
        try matches(frame, next, precise: false)
          || (span.contains(predicted) && matches(frame, predicted, precise: false))
      else { return nil }
      velocity = CGPoint(x: next.midX - previous.midX, y: next.midY - previous.midY)
      request.inputObservation = result
      previous = next
      lost = false
      return span.intersection(FilmMask.unit)
    } catch { return nil }
  }
}

final class VideoGuard {
  private let fixed: [CGRect]
  private var followers = [FilmTracker]()
  private let context = CIContext(options: [.cacheIntermediates: false])
  private(set) var blocked = false
  init(_ masks: [FilmMask], reference: CGImage?) throws {
    guard masks.allSatisfy(\.valid) else { throw FilmError("遮挡范围无效。") }
    fixed = masks.filter { !$0.follows }.map(\.rect)
    for m in masks where m.follows {
      guard let reference else { throw FilmError("缺少追踪参考帧。") }
      followers.append(try FilmTracker(box: m.rect, referenceImage: reference, context: context))
    }
  }
  func render(_ input: CVPixelBuffer, into output: CVPixelBuffer) throws {
    // Never hand an unverified frame to the writer, even if a caller retries.
    let failure = FilmError("追踪中断，已停在最后一帧可确认的画面。")
    guard !blocked else { throw failure }
    var boxes = fixed
    for tracker in followers {
      guard let r = tracker.next(input) else {
        blocked = true
        throw failure
      }
      boxes.append(r)
    }
    let source = CIImage(cvPixelBuffer: input)
    let frame = try FilmMask.cover(source, boxes: boxes)
    guard CVPixelBufferGetWidth(output) == CVPixelBufferGetWidth(input),
      CVPixelBufferGetHeight(output) == CVPixelBufferGetHeight(input)
    else { throw FilmError("录屏大小发生变化。") }
    // startTask surfaces rendering failures instead of reusing stale pixels.
    let task = try context.startTask(toRender: frame, to: CIRenderDestination(pixelBuffer: output))
    try task.waitUntilCompleted()
  }
}

// Each session owns only its dedicated directory. An advisory lock prevents
// a second running instance from deleting another instance's active work.
final class MovieWorkspace {
  let folder: URL
  var source: URL { folder.appendingPathComponent("capture.mov") }
  private var lock: Int32 = -1
  private static var root: URL {
    FileManager.default.temporaryDirectory.appendingPathComponent(
      Bundle.main.bundleIdentifier ?? "studio.safeshot.tests", isDirectory: true
    ).appendingPathComponent("PrivateRecordings", isDirectory: true)
  }
  static func purgeAbandoned() {
    let fm = FileManager.default
    for dir in (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
    where UUID(uuidString: dir.lastPathComponent) != nil {
      let fd = open(dir.appendingPathComponent(".owner").path, O_RDWR | O_NOFOLLOW)
      if fd >= 0 {
        if flock(fd, LOCK_EX | LOCK_NB) == 0 { try? fm.removeItem(at: dir) }
        close(fd)
      }
    }
  }
  init() throws {
    folder = Self.root.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(
      at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    lock = open(folder.appendingPathComponent(".owner").path, O_RDWR | O_CREAT | O_EXCL, 0o600)
    guard lock >= 0, flock(lock, LOCK_EX | LOCK_NB) == 0 else { throw FilmError("无法创建录屏工作区。") }
  }
  deinit {
    try? FileManager.default.removeItem(at: folder)
    if lock >= 0 { close(lock) }
  }
}
