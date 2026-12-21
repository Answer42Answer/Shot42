import AVFoundation
import AppKit
import CoreImage
import SwiftUI
import XCTest

@testable import SafeShot

final class RecordingP3Tests: XCTestCase {

  private func makeSyntheticVideo(
    in folder: URL, name: String = "capture.mov", size: CGSize = CGSize(width: 320, height: 180),
    duration: Double = 2.0, fps: Int = 10, color: CIColor = CIColor(red: 0.12, green: 0.18, blue: 0.28)
  ) async throws -> URL {
    let url = folder.appendingPathComponent(name)
    let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
    let input = AVAssetWriterInput(
      mediaType: .video,
      outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.h264,
        AVVideoWidthKey: Int(size.width),
        AVVideoHeightKey: Int(size.height),
      ])
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(
      assetWriterInput: input,
      sourcePixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        kCVPixelBufferWidthKey as String: Int(size.width),
        kCVPixelBufferHeightKey as String: Int(size.height),
      ])
    writer.add(input)
    XCTAssertTrue(writer.startWriting())
    writer.startSession(atSourceTime: .zero)
    let ctx = CIContext()
    let ci = CIImage(color: color).cropped(to: CGRect(origin: .zero, size: size))
    let totalFrames = max(2, Int((duration * Double(fps)).rounded()))
    for i in 0..<totalFrames {
      while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
      var pb: CVPixelBuffer?
      CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &pb)
      ctx.render(ci, to: pb!)
      adaptor.append(pb!, withPresentationTime: filmTime(Double(i) / Double(fps)))
    }
    writer.endSession(atSourceTime: filmTime(duration))
    input.markAsFinished()
    await writer.finishWriting()
    XCTAssertEqual(writer.status, .completed)
    return url
  }

  func testCameraFrameProviderCompositesAndExportsSafely() async throws {
    let ws = try MovieWorkspace()
    _ = try await makeSyntheticVideo(
      in: ws.folder, name: "capture.mov", duration: 2.0, fps: 10,
      color: CIColor(red: 0.1, green: 0.2, blue: 0.8))
    let camURL = try await makeSyntheticVideo(
      in: ws.folder, name: "camera.mov", size: CGSize(width: 160, height: 160), duration: 2.0,
      fps: 10, color: CIColor(red: 0.9, green: 0.15, blue: 0.15))

    var camSettings = CameraOverlaySettings()
    camSettings.corner = .bottomRight
    camSettings.scale = 0.30
    camSettings.shape = .circle
    let provider = CameraFrameProvider(cameraURL: camURL, settings: camSettings, fps: 10)

    let blueCanvas = CIImage(color: CIColor(red: 0.1, green: 0.2, blue: 0.8))
      .cropped(to: CGRect(x: 0, y: 0, width: 320, height: 180))
    let composited = provider.composite(over: blueCanvas, at: 0.5, zoomScale: 1.0)
    XCTAssertEqual(composited.extent, blueCanvas.extent)

    // Sample inside bottom-right bubble center (should be red from camera.mov)
    let ctx = CIContext()
    var px = [UInt8](repeating: 0, count: 4)
    ctx.render(
      composited, toBitmap: &px, rowBytes: 4, bounds: CGRect(x: 284, y: 34, width: 1, height: 1),
      format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())
    XCTAssertGreaterThan(px[0], 170, "Bottom-right PiP center should show red webcam feed")

    // Full FilmMix export with camera PiP + keystroke HUD + Smart Zoom + motion blur
    let take = FilmTake(
      workspace: ws, audio: [], warnings: [], fps: 10, shields: 0, events: nil, cameraURL: camURL)
    var edits = FilmEdits(duration: 2.0, audio: [])
    edits.cameraStyle = camSettings
    edits.zooms = [ZoomSegment(start: 0.4, end: 1.4, scale: 1.8, mode: .manual(x: 0.3, y: 0.3))]
    edits.motionBlur = 0.5
    edits.customKeystrokes = [KeystrokeEvent(t: 0.2, endT: 1.6, label: "⌘⇧4")]
    edits.frameStyle.background = .gradient(0)

    let mix = try await FilmMix.make(take, edits)
    let outURL = ws.folder.appendingPathComponent("out-p3.mp4")
    try await mix.export(to: outURL) { _ in }
    XCTAssertTrue(FileManager.default.fileExists(atPath: outURL.path))
  }

  func testKeystrokeHUDFadeAndTrimRemapping() throws {
    let ev = KeystrokeEvent(t: 2.0, endT: 3.6, label: "⌘K")
    var edits = FilmEdits(duration: 5.0, audio: [])
    edits.customKeystrokes = [ev]

    // Keep [1.0, 5.0] -> keystroke shifts to [1.0, 2.6]
    try edits.apply(1.0, 5.0, keep: true)
    XCTAssertEqual(edits.customKeystrokes.count, 1)
    XCTAssertEqual(edits.customKeystrokes[0].t, 1.0, accuracy: 0.01)
    XCTAssertEqual(edits.customKeystrokes[0].endT, 2.6, accuracy: 0.01)

    let comp = KeystrokeCompositor(events: edits.customKeystrokes, settings: KeystrokeSettings())
    XCTAssertNil(comp.activeKeystroke(at: 0.5))
    let mid = comp.activeKeystroke(at: 1.8)!
    XCTAssertEqual(mid.label, "⌘K")
    XCTAssertEqual(mid.alpha, 1.0, accuracy: 0.01)

    let fading = comp.activeKeystroke(at: 2.55)!
    XCTAssertLessThan(fading.alpha, 0.4)

    let base = CIImage(color: CIColor(red: 0.1, green: 0.1, blue: 0.1))
      .cropped(to: CGRect(x: 0, y: 0, width: 640, height: 360))
    let rendered = comp.composite(over: base, at: 1.8)
    XCTAssertEqual(rendered.extent, base.extent)
  }

  func testMotionBlurIsZeroWhenStaticAndActiveWhenPanning() {
    let rect = CGRect(x: 0, y: 0, width: 200, height: 100)
    let left = CIImage(color: CIColor(red: 0, green: 0, blue: 0)).cropped(to: CGRect(x: 0, y: 0, width: 100, height: 100))
    let right = CIImage(color: CIColor(red: 1, green: 1, blue: 1)).cropped(to: CGRect(x: 100, y: 0, width: 100, height: 100))
    let split = right.composited(over: left).cropped(to: rect)

    let staticOut = MotionBlurCompositor.apply(to: split, velocityX: 0.0, velocityY: 0.0, strength: 0.8)
    let ctx = CIContext()
    var sharpPx = [UInt8](repeating: 0, count: 4)
    ctx.render(
      staticOut, toBitmap: &sharpPx, rowBytes: 4, bounds: CGRect(x: 98, y: 50, width: 1, height: 1),
      format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())
    XCTAssertEqual(sharpPx[0], 0, "Static frame must stay 100% razor-sharp")

    let panOut = MotionBlurCompositor.apply(to: split, velocityX: 1.2, velocityY: 0.0, strength: 1.0)
    var blurPx = [UInt8](repeating: 0, count: 4)
    ctx.render(
      panOut, toBitmap: &blurPx, rowBytes: 4, bounds: CGRect(x: 98, y: 50, width: 1, height: 1),
      format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())
    XCTAssertGreaterThan(blurPx[0], 20, "High horizontal pan velocity should smear across the edge")
  }

  @MainActor
  func testStudioViewAndSetupFitMinimumConstraintsWithP3() async throws {
    let ws = try MovieWorkspace()
    _ = try await makeSyntheticVideo(in: ws.folder, duration: 2.0, fps: 10)
    let take = FilmTake(workspace: ws, audio: [], warnings: [], fps: 10, shields: 0)
    let model = try await StudioModel.create(take)
    defer { model.close() }

    let host = NSHostingView(rootView: StudioView(model: model))
    host.frame = CGRect(x: 0, y: 0, width: 856, height: 590)
    host.layoutSubtreeIfNeeded()
    XCTAssertLessThanOrEqual(host.fittingSize.width, 856 + 1)
    XCTAssertLessThanOrEqual(host.fittingSize.height, 590 + 1)
  }
}
