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

// Check the original patch on every frame. Use Vision for local changes in scale
// only while tracking is continuous; reacquisition needs an unambiguous translation.
final class FilmTracker {
  private let sequence = VNSequenceRequestHandler()
  private var request: VNTrackObjectRequest
  private var previous: CGRect
  private let original: CGRect
  private let motion: WindowMotion
  private var velocity = CGPoint.zero
  private var reference: [Int] { motion.reference }
  private(set) var lost = false
  private var contrast = 0

  init(box: CGRect, referenceImage: CGImage) throws {
    guard FilmMask(rect: box).valid else { throw FilmError("追踪框无效。") }
    previous = box
    original = box
    guard let patch = WindowMotion(image: referenceImage, box: box) else {
      throw FilmError("追踪取样范围无效。")
    }
    motion = patch
    request = VNTrackObjectRequest(
      detectedObjectObservation: VNDetectedObjectObservation(boundingBox: FilmMask.flip(box)))
    request.trackingLevel = .accurate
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

  private func matches(_ buffer: CVPixelBuffer, _ box: CGRect, precise: Bool) -> Bool {
    guard FilmMask(rect: box).valid, let values = motion.signature(in: buffer, at: box) else {
      return false
    }
    let difference = zip(reference, values).reduce(0) { $0 + abs($1.0 - $1.1) }
    // Keep flat areas from matching a mostly white field after the text has gone.
    let variation = (values.max() ?? 0) - (values.min() ?? 0)
    guard variation >= 20 else { return false }
    if precise { return difference <= min(reference.count * 6, contrast / 4) }
    return difference <= min(reference.count * 32, max(reference.count * 4, contrast))
  }

  func next(_ buffer: CVPixelBuffer) -> CGRect? {
    let recovering = lost
    lost = true
    do {
      // Screen content often stays still for minutes. In particular, a screenshot
      // followed by an identical stream frame need not produce a Vision motion result.
      if !recovering, matches(buffer, previous, precise: true) {
        lost = false
        return previous.insetBy(dx: -original.width * 0.12, dy: -original.height * 0.15)
          .intersection(FilmMask.unit)
      }
      switch motion.locate(in: buffer, near: previous, recovering: recovering) {
      case .found(let box):
        // Independently verify the whole patch before accepting sparse color probes.
        if matches(buffer, box, precise: recovering) {
          velocity = CGPoint(x: box.midX - previous.midX, y: box.midY - previous.midY)
          previous = box
          request.inputObservation = VNDetectedObjectObservation(boundingBox: FilmMask.flip(box))
          lost = false
          return box.insetBy(dx: -original.width * 0.12, dy: -original.height * 0.15)
            .intersection(FilmMask.unit)
        }
      case .ambiguous: return nil
      case .missing: break
      }
      guard !recovering else { return nil }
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
        matches(buffer, next, precise: false)
          || (span.contains(predicted) && matches(buffer, predicted, precise: false))
      else { return nil }
      velocity = CGPoint(x: next.midX - previous.midX, y: next.midY - previous.midY)
      request.inputObservation = result
      previous = next
      lost = false
      return span.intersection(FilmMask.unit)
    } catch { return nil }
  }
}

enum TrackingIssue: Error { case unconfirmed }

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
      followers.append(try FilmTracker(box: m.rect, referenceImage: reference))
    }
  }
  func render(_ input: CVPixelBuffer, into output: CVPixelBuffer) throws {
    // Update all targets even if one is obscured. An incomplete set of boxes
    // must never reach the writer.
    let tracked = followers.compactMap { $0.next(input) }
    blocked = tracked.count != followers.count
    guard !blocked else { throw TrackingIssue.unconfirmed }
    let boxes = fixed + tracked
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
