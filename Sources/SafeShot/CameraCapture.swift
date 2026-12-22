@preconcurrency import AVFoundation
import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation
import os

struct VideoInputDevice: Identifiable, Equatable, Hashable {
  let id: String
  let name: String

  static func available() -> [VideoInputDevice] {
    let discovery = AVCaptureDevice.DiscoverySession(
      deviceTypes: [.builtInWideAngleCamera, .external, .continuityCamera],
      mediaType: .video, position: .unspecified)
    return discovery.devices.map { VideoInputDevice(id: $0.uniqueID, name: $0.localizedName) }
  }

  static func resolve(uniqueID: String?) -> AVCaptureDevice? {
    let discovery = AVCaptureDevice.DiscoverySession(
      deviceTypes: [.builtInWideAngleCamera, .external, .continuityCamera],
      mediaType: .video, position: .unspecified)
    if let uniqueID, !uniqueID.isEmpty,
      let match = discovery.devices.first(where: { $0.uniqueID == uniqueID })
    {
      return match
    }
    return discovery.devices.first
  }
}

enum CameraShape: String, CaseIterable, Identifiable, Equatable {
  case circle
  case squircle
  case rectangle

  var id: String { rawValue }

  var title: String {
    switch self {
    case .circle: return tr("圆形", "Circle")
    case .squircle: return tr("圆角", "Squircle")
    case .rectangle: return tr("矩形", "Rect")
    }
  }
}

enum CameraCorner: String, CaseIterable, Identifiable, Equatable {
  case topLeft
  case topRight
  case bottomLeft
  case bottomRight

  var id: String { rawValue }

  var title: String {
    switch self {
    case .topLeft: return tr("左上", "TL")
    case .topRight: return tr("右上", "TR")
    case .bottomLeft: return tr("左下", "BL")
    case .bottomRight: return tr("右下", "BR")
    }
  }
}

struct CameraOverlaySettings: Equatable {
  var enabled: Bool = true
  var corner: CameraCorner = .bottomRight
  var scale: Double = 0.22
  var shape: CameraShape = .circle
  var mirror: Bool = true
  var borderWidth: Double = 2.5
  var shadow: Double = 0.45
  var shrinkDuringZoom: Bool = true
}

/// Floating non-activating webcam preview bubble shown during setup & recording.
/// Automatically excluded from `SCStream` because it belongs to Shot42's own PID.
@MainActor final class CameraPreviewBubbleController {
  private var panel: ShotPanel?
  private var ownedSession: AVCaptureSession?
  private var currentDeviceID: String?

  func show(deviceID: String?, on screen: NSScreen) {
    guard AVCaptureDevice.authorizationStatus(for: .video) == .authorized,
      let device = VideoInputDevice.resolve(uniqueID: deviceID)
    else {
      hide()
      return
    }
    if panel != nil && ownedSession != nil && currentDeviceID == device.uniqueID {
      panel?.orderFrontRegardless()
      return
    }
    hide()

    let capture = AVCaptureSession()
    capture.sessionPreset = .medium
    guard let input = try? AVCaptureDeviceInput(device: device), capture.canAddInput(input) else {
      return
    }
    capture.addInput(input)
    presentPanel(for: capture, on: screen)
    self.ownedSession = capture
    self.currentDeviceID = device.uniqueID
    DispatchQueue.global(qos: .userInitiated).async {
      capture.startRunning()
    }
  }

  /// Attaches the floating preview bubble to an existing `AVCaptureSession` (e.g. `CameraTrackRecorder`)
  /// so only one capture session opens the camera hardware at a time.
  func show(sharedSession: AVCaptureSession, on screen: NSScreen) {
    hide()
    presentPanel(for: sharedSession, on: screen)
  }

  private func presentPanel(for capture: AVCaptureSession, on screen: NSScreen) {
    let size: CGFloat = 148
    let visible = screen.visibleFrame
    let origin = CGPoint(x: visible.maxX - size - 24, y: visible.minY + 96)
    let bubble = ShotPanel(CGRect(origin: origin, size: CGSize(width: size, height: size)))
    bubble.styleMask.insert(.nonactivatingPanel)
    bubble.isOpaque = false
    bubble.backgroundColor = .clear
    bubble.hasShadow = true
    bubble.isMovableByWindowBackground = true

    let container = NSView(frame: CGRect(origin: .zero, size: CGSize(width: size, height: size)))
    container.wantsLayer = true
    container.layer?.cornerRadius = size / 2
    container.layer?.masksToBounds = true
    container.layer?.borderWidth = 2.5
    container.layer?.borderColor = NSColor.white.withAlphaComponent(0.9).cgColor

    let previewLayer = AVCaptureVideoPreviewLayer(session: capture)
    previewLayer.videoGravity = .resizeAspectFill
    previewLayer.frame = container.bounds
    previewLayer.setAffineTransform(CGAffineTransform(scaleX: -1, y: 1))
    container.layer?.addSublayer(previewLayer)

    bubble.contentView = container
    bubble.orderFrontRegardless()
    self.panel = bubble
  }

  func hide() {
    panel?.orderOut(nil)
    panel?.contentView = nil
    panel = nil
    currentDeviceID = nil
    if let old = ownedSession {
      ownedSession = nil
      DispatchQueue.global(qos: .utility).async {
        old.stopRunning()
      }
    }
  }
}

/// Records sidecar `camera.mov` synchronized to `FilmCapture`'s recording clock.
final class CameraTrackRecorder: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate,
  @unchecked Sendable
{
  let outputURL: URL
  private let queue = DispatchQueue(label: "studio.safeshot.camera", qos: .userInitiated)
  private let timestampProvider: @Sendable () -> Double?
  private var session: AVCaptureSession?
  private var writer: AVAssetWriter?
  private var input: AVAssetWriterInput?
  private var startedSession = false
  private var lastTime = -1.0
  private var finished = false

  init(outputURL: URL, timestamp: @escaping @Sendable () -> Double?) {
    self.outputURL = outputURL
    self.timestampProvider = timestamp
  }

  @discardableResult
  func start(deviceID: String?) throws -> AVCaptureSession {
    guard let device = VideoInputDevice.resolve(uniqueID: deviceID) else {
      throw FilmError(tr("未找到可用摄像头。", "No camera device found."))
    }
    let capture = AVCaptureSession()
    capture.sessionPreset = .hd1280x720
    let devInput = try AVCaptureDeviceInput(device: device)
    guard capture.canAddInput(devInput) else {
      throw FilmError(tr("无法打开摄像头。", "Could not open camera."))
    }
    capture.addInput(devInput)

    let output = AVCaptureVideoDataOutput()
    output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
    output.alwaysDiscardsLateVideoFrames = true
    output.setSampleBufferDelegate(self, queue: queue)
    guard capture.canAddOutput(output) else {
      throw FilmError(tr("无法配置摄像头输出。", "Could not configure camera output."))
    }
    capture.addOutput(output)

    self.session = capture
    queue.async { capture.startRunning() }
    return capture
  }

  func captureOutput(
    _ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer,
    from connection: AVCaptureConnection
  ) {
    guard !finished, let t = timestampProvider(), t >= 0, t > lastTime + 0.005 else { return }
    guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

    if writer == nil {
      let w = CVPixelBufferGetWidth(pixelBuffer)
      let h = CVPixelBufferGetHeight(pixelBuffer)
      guard w >= 32, h >= 32, let assetWriter = try? AVAssetWriter(outputURL: outputURL, fileType: .mov) else {
        return
      }
      let videoInput = AVAssetWriterInput(
        mediaType: .video,
        outputSettings: [
          AVVideoCodecKey: AVVideoCodecType.h264,
          AVVideoWidthKey: w,
          AVVideoHeightKey: h,
          AVVideoCompressionPropertiesKey: [
            AVVideoMaxKeyFrameIntervalKey: 30,
            AVVideoAllowFrameReorderingKey: false,
          ],
        ])
      videoInput.expectsMediaDataInRealTime = true
      guard assetWriter.canAdd(videoInput) else { return }
      assetWriter.add(videoInput)
      guard assetWriter.startWriting() else { return }
      assetWriter.startSession(atSourceTime: .zero)
      self.writer = assetWriter
      self.input = videoInput
      self.startedSession = true
    }

    guard let writer, let input, writer.status == .writing, input.isReadyForMoreMediaData else {
      return
    }
    var timing = CMSampleTimingInfo(
      duration: CMTime(value: 1, timescale: 30),
      presentationTimeStamp: filmTime(t),
      decodeTimeStamp: .invalid)
    var retimed: CMSampleBuffer?
    guard
      CMSampleBufferCreateCopyWithNewTiming(
        allocator: kCFAllocatorDefault, sampleBuffer: sampleBuffer, sampleTimingEntryCount: 1,
        sampleTimingArray: &timing, sampleBufferOut: &retimed) == noErr,
      let retimed
    else { return }
    if input.append(retimed) {
      lastTime = t
    }
  }

  func finish(discard: Bool = false) async -> URL? {
    let captureToStop: AVCaptureSession? = queue.sync {
      finished = true
      let s = session
      session = nil
      return s
    }
    if let captureToStop {
      await Task.detached(priority: .utility) {
        captureToStop.stopRunning()
      }.value
    }

    let (w, inp, didStart, hasFrames): (AVAssetWriter?, AVAssetWriterInput?, Bool, Bool) =
      queue.sync {
        (writer, input, startedSession, lastTime >= 0)
      }
    guard let w, let inp, didStart, hasFrames, !discard else {
      w?.cancelWriting()
      try? FileManager.default.removeItem(at: outputURL)
      return nil
    }
    inp.markAsFinished()
    await w.finishWriting()
    guard w.status == .completed else {
      try? FileManager.default.removeItem(at: outputURL)
      return nil
    }
    return outputURL
  }
}

/// Thread-safe, single-track-compatible webcam PiP compositor for `AVVideoComposition`.
/// Uses `AVAssetImageGenerator` with a quantized frame cache so `AVVideoComposition(asset:applyingCIFiltersWithHandler:)`
/// never needs a second video track.
final class CameraFrameProvider: @unchecked Sendable {
  let settings: CameraOverlaySettings
  private struct BakedDecoration {
    let key: String
    let mask: CIImage?
    let shadow: CIImage?
    let border: CIImage?
  }
  private let generator: AVAssetImageGenerator
  private let fps: Double
  private let cacheLock = OSAllocatedUnfairLock(initialState: [Int: CIImage]())
  private let decoLock = OSAllocatedUnfairLock<BakedDecoration?>(initialState: nil)

  init(cameraURL: URL, settings: CameraOverlaySettings, fps: Int = 30) {
    self.settings = settings
    self.fps = Double(max(10, min(60, fps)))
    let asset = AVURLAsset(url: cameraURL)
    let gen = AVAssetImageGenerator(asset: asset)
    gen.appliesPreferredTrackTransform = true
    gen.maximumSize = CGSize(width: 640, height: 640)
    gen.requestedTimeToleranceBefore = CMTime(seconds: 0.05, preferredTimescale: 600)
    gen.requestedTimeToleranceAfter = CMTime(seconds: 0.05, preferredTimescale: 600)
    self.generator = gen
  }

  private func frame(at sourceTime: Double) -> CIImage? {
    let bucket = max(0, Int((sourceTime * fps).rounded()))
    if let cached = cacheLock.withLock({ $0[bucket] }) {
      return cached
    }
    let t = CMTime(seconds: Double(bucket) / fps, preferredTimescale: 600)
    guard let cg = try? generator.copyCGImage(at: t, actualTime: nil) else { return nil }
    let ci = CIImage(cgImage: cg)
    cacheLock.withLock { map in
      if map.count > 24 { map.removeAll(keepingCapacity: true) }
      map[bucket] = ci
    }
    return ci
  }

  func composite(over canvas: CIImage, at sourceTime: Double, zoomScale: Double) -> CIImage {
    guard settings.enabled, let cam = frame(at: sourceTime), !cam.extent.isEmpty else {
      return canvas
    }
    let ext = canvas.extent
    guard ext.width > 32, ext.height > 32 else { return canvas }

    // Shrink smoothly when Smart Zoom is active so the presenter bubble stays out of the way
    let zoomFactor: Double
    if settings.shrinkDuringZoom && zoomScale > 1.05 {
      let f = min(1.0, (zoomScale - 1.05) / 0.5)
      zoomFactor = 1.0 - 0.30 * f
    } else {
      zoomFactor = 1.0
    }

    let baseDim = min(ext.width, ext.height) * CGFloat(min(0.42, max(0.10, settings.scale)) * zoomFactor)
    let targetW: CGFloat = settings.shape == .rectangle ? baseDim * 1.33 : baseDim
    let targetH: CGFloat = baseDim

    // Center-crop camera frame to match target aspect ratio
    let targetAspect = targetW / max(1, targetH)
    let camExt = cam.extent
    let camAspect = camExt.width / max(1, camExt.height)
    let cropRect: CGRect
    if camAspect > targetAspect {
      let cw = camExt.height * targetAspect
      cropRect = CGRect(x: camExt.midX - cw / 2, y: camExt.minY, width: cw, height: camExt.height)
    } else {
      let ch = camExt.width / targetAspect
      cropRect = CGRect(x: camExt.minX, y: camExt.midY - ch / 2, width: camExt.width, height: ch)
    }

    var cropped = cam.cropped(to: cropRect)
    if settings.mirror {
      cropped = cropped
        .transformed(by: CGAffineTransform(scaleX: -1, y: 1))
        .transformed(by: CGAffineTransform(translationX: cropRect.minX + cropRect.maxX, y: 0))
    }

    let margin = min(ext.width, ext.height) * 0.04
    let destX: CGFloat
    let destY: CGFloat
    switch settings.corner {
    case .bottomLeft:
      destX = ext.minX + margin
      destY = ext.minY + margin
    case .bottomRight:
      destX = ext.maxX - margin - targetW
      destY = ext.minY + margin
    case .topLeft:
      destX = ext.minX + margin
      destY = ext.maxY - margin - targetH
    case .topRight:
      destX = ext.maxX - margin - targetW
      destY = ext.maxY - margin - targetH
    }
    let destRect = CGRect(x: destX.rounded(), y: destY.rounded(), width: targetW.rounded(), height: targetH.rounded())

    let sx = destRect.width / max(1, cropped.extent.width)
    let sy = destRect.height / max(1, cropped.extent.height)
    let tx = destRect.minX - cropped.extent.minX * sx
    let ty = destRect.minY - cropped.extent.minY * sy
    var placed = cropped
      .transformed(by: CGAffineTransform(a: sx, b: 0, c: 0, d: sy, tx: tx, ty: ty))
      .cropped(to: destRect)

    let radius: CGFloat
    switch settings.shape {
    case .circle: radius = min(destRect.width, destRect.height) / 2
    case .squircle: radius = min(destRect.width, destRect.height) * 0.24
    case .rectangle: radius = min(destRect.width, destRect.height) * 0.10
    }

    let key = "\(Int(destRect.minX.rounded()))x\(Int(destRect.minY.rounded()))x\(Int(destRect.width.rounded()))x\(Int(destRect.height.rounded()))-\(settings.shape.rawValue)-\(Int((settings.shadow * 100).rounded()))-\(Int((settings.borderWidth * 10).rounded()))"
    let deco: BakedDecoration
    if let hit = decoLock.withLock({ $0 }), hit.key == key {
      deco = hit
    } else {
      let ciCtx = ImageBackgroundRenderer.sharedCIContext
      var bakedMask: CIImage?
      let maskGen = CIFilter.roundedRectangleGenerator()
      maskGen.extent = destRect
      maskGen.radius = Float(radius)
      maskGen.color = CIColor(red: 1, green: 1, blue: 1, alpha: 1)
      if let m = maskGen.outputImage?.cropped(to: destRect),
        let cg = ciCtx.createCGImage(m, from: destRect)
      {
        bakedMask = CIImage(cgImage: cg)
          .transformed(by: CGAffineTransform(translationX: destRect.minX, y: destRect.minY))
      }
      var bakedShadow: CIImage?
      if settings.shadow > 0.01 {
        let blur = max(4, min(destRect.width, destRect.height) * 0.08 * CGFloat(settings.shadow))
        let shadowGen = CIFilter.roundedRectangleGenerator()
        shadowGen.extent = destRect
        shadowGen.radius = Float(radius)
        shadowGen.color = CIColor(red: 0, green: 0, blue: 0, alpha: CGFloat(settings.shadow * 0.65))
        if let sImg = shadowGen.outputImage {
          let pad = blur * 2.5
          let sRect = destRect.insetBy(dx: -pad, dy: -pad).intersection(ext)
          let blurred = sImg
            .transformed(by: CGAffineTransform(translationX: 0, y: -blur * 0.35))
            .applyingGaussianBlur(sigma: Double(blur))
            .cropped(to: sRect)
          if let cg = ciCtx.createCGImage(blurred, from: sRect) {
            bakedShadow = CIImage(cgImage: cg)
              .transformed(by: CGAffineTransform(translationX: sRect.minX, y: sRect.minY))
          }
        }
      }
      var bakedBorder: CIImage?
      if settings.borderWidth > 0.2 {
        let bw = CGFloat(settings.borderWidth) * max(1.0, min(ext.width, ext.height) / 900.0)
        let borderRect = destRect.insetBy(dx: -bw, dy: -bw)
        let bClip = borderRect.intersection(ext)
        let borderGen = CIFilter.roundedRectangleGenerator()
        borderGen.extent = borderRect
        borderGen.radius = Float(radius + bw)
        borderGen.color = CIColor(red: 1, green: 1, blue: 1, alpha: 0.92)
        if let bImg = borderGen.outputImage?.cropped(to: bClip),
          let cg = ciCtx.createCGImage(bImg, from: bClip)
        {
          bakedBorder = CIImage(cgImage: cg)
            .transformed(by: CGAffineTransform(translationX: bClip.minX, y: bClip.minY))
        }
      }
      deco = BakedDecoration(key: key, mask: bakedMask, shadow: bakedShadow, border: bakedBorder)
      decoLock.withLock { $0 = deco }
    }

    if let mask = deco.mask {
      let blend = CIFilter.blendWithAlphaMask()
      blend.inputImage = placed
      blend.backgroundImage = CIImage.empty()
      blend.maskImage = mask
      placed = blend.outputImage?.cropped(to: destRect) ?? placed
    }

    var result = canvas
    if let shadow = deco.shadow {
      result = shadow.composited(over: result)
    }
    if let border = deco.border {
      result = border.composited(over: result)
    }
    return placed.composited(over: result).cropped(to: ext)
  }
}
