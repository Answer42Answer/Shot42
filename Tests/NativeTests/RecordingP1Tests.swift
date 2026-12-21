import AVFoundation
import AppKit
import CoreImage
import SwiftUI
import XCTest

@testable import SafeShot

final class RecordingP1Tests: XCTestCase {

  private func makeSyntheticVideo(
    in folder: URL, name: String = "capture.mov", size: CGSize = CGSize(width: 320, height: 180),
    duration: Double = 2.0, fps: Int = 10, color: CIColor = CIColor(red: 0.1, green: 0.8, blue: 0.2)
  ) async throws -> URL {
    let url = folder.appendingPathComponent(name)
    let fileType: AVFileType = name.hasSuffix(".mp4") ? .mp4 : .mov
    let writer = try AVAssetWriter(outputURL: url, fileType: fileType)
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
      let buffer = pb!
      ctx.render(ci, to: buffer)
      adaptor.append(buffer, withPresentationTime: filmTime(Double(i) / Double(fps)))
    }
    writer.endSession(atSourceTime: filmTime(duration))
    input.markAsFinished()
    await writer.finishWriting()
    XCTAssertEqual(writer.status, .completed)
    return url
  }

  func testFrameStyleAspectAndEvenDimensions() {
    let src = CGSize(width: 1280, height: 720)
    for aspect in FrameAspect.allCases {
      var style = VideoFrameStyle()
      style.background = .gradient(0)
      style.aspect = aspect
      let out = style.outputSize(for: src)
      XCTAssertEqual(Int(out.width) % 2, 0, "Width must be even for \(aspect)")
      XCTAssertEqual(Int(out.height) % 2, 0, "Height must be even for \(aspect)")
      if let targetRatio = aspect.ratio {
        let actual = out.width / out.height
        XCTAssertEqual(actual, targetRatio, accuracy: 0.02, "Aspect ratio mismatch for \(aspect)")
      }
      let norm = style.normalizedContentRect(for: src)
      XCTAssertGreaterThan(norm.width, 0.2)
      XCTAssertGreaterThan(norm.height, 0.2)
      XCTAssertLessThanOrEqual(norm.maxX, 1.001)
      XCTAssertLessThanOrEqual(norm.maxY, 1.001)
    }
  }

  func testFrameStyleCompositorRendersBackgroundAndContent() {
    let src = CGSize(width: 320, height: 180)
    var style = VideoFrameStyle()
    style.background = .solid(RGBAColor(r: 0.9, g: 0.1, b: 0.1))
    style.padding = 0.15
    style.cornerRadius = 0.0
    style.shadow = 0.0
    let compositor = FrameStyleCompositor(style: style, sourceSize: src)
    let greenFrame = CIImage(color: CIColor(red: 0.1, green: 0.9, blue: 0.1))
      .cropped(to: CGRect(origin: .zero, size: src))
    let out = compositor.composite(greenFrame)
    XCTAssertEqual(out.extent.size, compositor.canvasSize)

    let ctx = CIContext()
    var corner = [UInt8](repeating: 0, count: 4)
    ctx.render(
      out, toBitmap: &corner, rowBytes: 4, bounds: CGRect(x: 4, y: 4, width: 1, height: 1),
      format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())
    XCTAssertGreaterThan(corner[0], 180, "Corner should show red background")
    XCTAssertLessThan(corner[1], 80)

    var center = [UInt8](repeating: 0, count: 4)
    ctx.render(
      out, toBitmap: &center, rowBytes: 4,
      bounds: CGRect(
        x: floor(compositor.canvasSize.width / 2), y: floor(compositor.canvasSize.height / 2),
        width: 1, height: 1),
      format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())
    XCTAssertGreaterThan(center[1], 180, "Center should show green video content")
    XCTAssertLessThan(center[0], 80)
  }

  func testSplitSpeedAndDeleteSegmentMath() throws {
    var edits = FilmEdits(duration: 4.0, audio: [])
    let rightIdx = try edits.split(at: 2.0)
    XCTAssertEqual(rightIdx, 1)
    XCTAssertEqual(edits.spans.count, 2)
    XCTAssertEqual(edits.duration, 4.0, accuracy: 0.001)

    try edits.setSpeed(2.0, forSegment: 1)
    XCTAssertEqual(edits.duration, 3.0, accuracy: 0.001)
    XCTAssertEqual(edits.sourceTime(1.0), 1.0, accuracy: 0.001)
    XCTAssertEqual(edits.sourceTime(2.5), 3.0, accuracy: 0.001)

    try edits.deleteSegment(0)
    XCTAssertEqual(edits.spans.count, 1)
    XCTAssertEqual(edits.duration, 1.0, accuracy: 0.001)
    XCTAssertEqual(edits.sourceTime(0.5), 3.0, accuracy: 0.001)
  }

  func testMixExportWithBackgroundAspectAndSpeed() async throws {
    let ws = try MovieWorkspace()
    _ = try await makeSyntheticVideo(in: ws.folder, duration: 2.0, fps: 10)
    let take = FilmTake(workspace: ws, audio: [], warnings: [], fps: 10, shields: 0)

    var edits = FilmEdits(duration: 2.0, audio: [])
    _ = try edits.split(at: 1.0)
    try edits.setSpeed(2.0, forSegment: 1)
    edits.frameStyle.background = .gradient(1)
    edits.frameStyle.aspect = .v9x16

    let mix = try await FilmMix.make(take, edits)
    XCTAssertEqual(mix.duration, 1.5, accuracy: 0.08)
    XCTAssertLessThan(mix.outputSize.width, mix.outputSize.height, "9:16 canvas should be vertical")

    let outURL = ws.folder.appendingPathComponent("out-p1.mp4")
    try await mix.export(to: outURL, resolution: .original) { _ in }
    let exported = AVURLAsset(url: outURL)
    let track = try await exported.loadTracks(withMediaType: .video).first!
    let natSize = try await track.load(.naturalSize)
    XCTAssertLessThan(natSize.width, natSize.height, "Exported MP4 must preserve 9:16 orientation")
    let dur = try await exported.load(.duration).seconds
    XCTAssertEqual(dur, 1.5, accuracy: 0.25)
  }

  func testExternalMP4ImportIntoStudioModel() async throws {
    let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(
      "shot42-ext-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let mp4URL = try await makeSyntheticVideo(in: tempDir, name: "demo.mp4", duration: 1.5, fps: 10)
    let take = try await FilmTake.importExternal(mp4URL)
    XCTAssertTrue(FileManager.default.fileExists(atPath: take.workspace.source.path))
    XCTAssertNotEqual(take.workspace.source, mp4URL)

    let model = try await StudioModel.create(take)
    let dur = await MainActor.run { model.duration }
    XCTAssertEqual(dur, 1.5, accuracy: 0.15)
    await MainActor.run { model.close() }
  }

  @MainActor
  func testStudioViewFitsMinimumWindowSize() async throws {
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
