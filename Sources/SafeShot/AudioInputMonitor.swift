@preconcurrency import AVFoundation
import Foundation

struct AudioInputDevice: Identifiable, Equatable {
  let id: String
  let name: String

  static func available() -> [AudioInputDevice] {
    let session = AVCaptureDevice.DiscoverySession(
      deviceTypes: [.microphone, .external], mediaType: .audio, position: .unspecified)
    return session.devices.map { AudioInputDevice(id: $0.uniqueID, name: $0.localizedName) }
  }

  static func resolve(uniqueID: String?) -> AVCaptureDevice? {
    if let uniqueID, !uniqueID.isEmpty, let match = AVCaptureDevice(uniqueID: uniqueID) {
      return match
    }
    return AVCaptureDevice.default(for: .audio)
  }
}

/// Lightweight real-time microphone RMS meter for pre-recording setup.
/// Stops automatically before recording starts so it never competes with capture.
final class AudioInputMonitor: NSObject, ObservableObject, AVCaptureAudioDataOutputSampleBufferDelegate,
  @unchecked Sendable
{
  @Published @MainActor private(set) var level: Double = 0
  private let queue = DispatchQueue(label: "studio.safeshot.mic.meter", qos: .utility)
  private var session: AVCaptureSession?
  @MainActor private var runningDeviceID: String?

  @MainActor func start(deviceID: String?) {
    guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
      stop()
      return
    }
    guard let device = AudioInputDevice.resolve(uniqueID: deviceID) else {
      stop()
      return
    }
    let resolvedID = device.uniqueID
    if runningDeviceID == resolvedID { return }
    stop()
    runningDeviceID = resolvedID
    queue.async { [weak self] in
      guard let self, let captureDevice = AudioInputDevice.resolve(uniqueID: resolvedID) else {
        return
      }
      let capture = AVCaptureSession()
      guard let input = try? AVCaptureDeviceInput(device: captureDevice), capture.canAddInput(input)
      else {
        return
      }
      let output = AVCaptureAudioDataOutput()
      guard capture.canAddOutput(output) else { return }
      capture.addInput(input)
      capture.addOutput(output)
      output.setSampleBufferDelegate(self, queue: self.queue)
      capture.startRunning()
      self.session = capture
    }
  }

  @MainActor func stop() {
    level = 0
    runningDeviceID = nil
    queue.async { [weak self] in
      self?.session?.stopRunning()
      self?.session = nil
    }
  }

  func captureOutput(
    _ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer,
    from connection: AVCaptureConnection
  ) {
    let rms = Self.rmsLevel(of: sampleBuffer)
    Task { @MainActor [weak self] in
      guard let self else { return }
      self.level = self.level * 0.35 + rms * 0.65
    }
  }

  static func rmsLevel(of sample: CMSampleBuffer) -> Double {
    guard let formatDesc = CMSampleBufferGetFormatDescription(sample),
      let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(formatDesc)?.pointee,
      let blockBuffer = CMSampleBufferGetDataBuffer(sample)
    else { return 0 }
    let byteCount = CMBlockBufferGetDataLength(blockBuffer)
    guard byteCount > 0 else { return 0 }
    var data = Data(count: byteCount)
    let status = data.withUnsafeMutableBytes { ptr -> OSStatus in
      guard let base = ptr.baseAddress else { return -1 }
      return CMBlockBufferCopyDataBytes(
        blockBuffer, atOffset: 0, dataLength: byteCount, destination: base)
    }
    guard status == noErr else { return 0 }

    let isFloat = (asbd.mFormatFlags & kAudioFormatFlagIsFloat) != 0
    let bits = Int(asbd.mBitsPerChannel)
    var sumSquares = 0.0
    var count = 0

    if isFloat && bits == 32 {
      data.withUnsafeBytes { raw in
        let floats = raw.bindMemory(to: Float.self)
        let step = max(1, floats.count / 256)
        for i in stride(from: 0, to: floats.count, by: step) {
          let v = Double(floats[i])
          if v.isFinite {
            sumSquares += v * v
            count += 1
          }
        }
      }
    } else if !isFloat && bits == 16 {
      data.withUnsafeBytes { raw in
        let ints = raw.bindMemory(to: Int16.self)
        let step = max(1, ints.count / 256)
        for i in stride(from: 0, to: ints.count, by: step) {
          let v = Double(ints[i]) / 32768.0
          sumSquares += v * v
          count += 1
        }
      }
    } else {
      return 0
    }
    guard count > 0 else { return 0 }
    let rms = sqrt(sumSquares / Double(count))
    // Map perceptual dB (-54 dB .. -4 dB) to 0...1
    let db = 20.0 * log10(max(rms, 1e-6))
    return min(1.0, max(0.0, (db + 54.0) / 50.0))
  }
}
