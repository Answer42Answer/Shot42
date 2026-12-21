import AVFoundation
import AppKit
import ImageIO
import SwiftUI
import XCTest

@testable import SafeShot

@MainActor final class RecordingP0Tests: XCTestCase {
  private func syntheticTake(frames: Int = 18, fps: Int = 15) async throws -> FilmTake {
    let size = CGSize(width: 320, height: 200)
    let capture = try FilmCapture(size: size, options: RecordOptions(fps: fps), reference: nil)
    let start = hostSeconds() - 2
    for i in 0..<frames {
      var pb: CVPixelBuffer?
      XCTAssertEqual(
        CVPixelBufferCreate(
          nil, Int(size.width), Int(size.height), kCVPixelFormatType_32BGRA,
          [kCVPixelBufferIOSurfacePropertiesKey as String: [:]] as CFDictionary, &pb),
        kCVReturnSuccess)
      let buf = try XCTUnwrap(pb)
      CVPixelBufferLockBaseAddress(buf, [])
      let ptr = CVPixelBufferGetBaseAddress(buf)!.assumingMemoryBound(to: UInt8.self)
      let row = CVPixelBufferGetBytesPerRow(buf)
      for y in 0..<Int(size.height) {
        let rowPtr = ptr + y * row
        for x in 0..<Int(size.width) {
          let moving = abs(x - (30 + i * 14)) < 18 && abs(y - 100) < 18
          rowPtr[x * 4] = moving ? 240 : UInt8((y * 255) / Int(size.height))
          rowPtr[x * 4 + 1] = moving ? 90 : 120
          rowPtr[x * 4 + 2] = moving ? 70 : 210
          rowPtr[x * 4 + 3] = 255
        }
      }
      CVPixelBufferUnlockBaseAddress(buf, [])
      try capture.push(buf, hostTime: start + Double(i) / Double(fps))
    }
    let finished = try await capture.finish(now: start + Double(frames) / Double(fps))
    return try XCTUnwrap(finished)
  }

  func testGIFExporterProducesMultiFrameValidGIF() async throws {
    let take = try await syntheticTake(frames: 18, fps: 15)
    let edits = FilmEdits(duration: 1.2, audio: [])
    let mix = try await FilmMix.make(take, edits)
    let gifURL = take.workspace.folder.appendingPathComponent("test.gif")
    final class ProgressBox: @unchecked Sendable { var value = 0.0 }
    let box = ProgressBox()
    try await GIFExporter.export(mix: mix, preset: .compact, to: gifURL) { p in
      box.value = p
    }
    XCTAssertEqual(box.value, 1.0, accuracy: 0.01)
    let src = try XCTUnwrap(CGImageSourceCreateWithURL(gifURL as CFURL, nil))
    let count = CGImageSourceGetCount(src)
    XCTAssertGreaterThanOrEqual(count, 10)
    let firstFrame = try XCTUnwrap(CGImageSourceCreateImageAtIndex(src, 0, nil))
    XCTAssertEqual(firstFrame.width, 320)
    XCTAssertEqual(firstFrame.height, 200)
  }

  func testQuickAccessVideoCardCopyConvertGIFAndEditHandoff() async throws {
    _ = NSApplication.shared
    let screen = try XCTUnwrap(NSScreen.main)
    let take = try await syntheticTake(frames: 12, fps: 12)
    let edits = FilmEdits(duration: 1.0, audio: [])
    let mix = try await FilmMix.make(take, edits)
    let mp4URL = take.workspace.folder.appendingPathComponent("quick.mp4")
    try await mix.export(to: mp4URL) { _ in }
    let gen = AVAssetImageGenerator(asset: mix.composition)
    let poster = try await gen.image(at: .zero).image

    let app = SafeShotApp()
    let board = NSPasteboard.withUniqueName()
    app.reviewClipboard = board
    app.presentShot = { panel, _ in XCTAssertFalse(panel.isVisible) }
    defer {
      app.clearQuick()
      board.releaseGlobally()
    }

    app.previewVideo(take, fileURL: mp4URL, poster: poster, duration: 1.0, isGIF: false, on: screen)
    XCTAssertEqual(app.quickModel.items.count, 1)
    let item = try XCTUnwrap(app.quickModel.items.first)
    XCTAssertNotNil(item.video)
    XCTAssertFalse(item.video!.isGIF)
    XCTAssertTrue(item.video!.provider().hasItemConformingToTypeIdentifier("public.mpeg-4"))

    // Copy action puts persistent file URL on pasteboard that survives clearQuick().
    app.quickModel.onAction?(item.id, "copy")
    let urls = board.readObjects(forClasses: [NSURL.self]) as? [URL]
    let copiedPath = try XCTUnwrap(urls?.first?.path)
    XCTAssertTrue(FileManager.default.fileExists(atPath: copiedPath))
    XCTAssertNotEqual(copiedPath, mp4URL.path)

    // Convert to GIF action updates item payload and copies persistent GIF file URL.
    app.quickModel.onAction?(item.id, "gif")
    let deadline = Date().addingTimeInterval(6)
    while app.quickModel.items.first?.video?.isGIF != true && Date() < deadline {
      try await Task.sleep(for: .milliseconds(30))
    }
    let converted = try XCTUnwrap(app.quickModel.items.first?.video)
    XCTAssertTrue(converted.isGIF)
    XCTAssertTrue(FileManager.default.fileExists(atPath: converted.fileURL.path))
    XCTAssertTrue(converted.provider().hasItemConformingToTypeIdentifier("com.compuserve.gif"))

    app.clearQuick()
    XCTAssertTrue(FileManager.default.fileExists(atPath: copiedPath))
    XCTAssertTrue(FileManager.default.fileExists(atPath: converted.fileURL.path))
  }

  func testRecordingSetupAndFilmControlsFitWithAllIndicatorsEnabled() throws {
    _ = NSApplication.shared
    let app = SafeShotApp()
    let model = MovieController(
      owner: app, shade: RecordingShade(present: { XCTAssertFalse($0.isVisible) }))
    defer { model.endReview() }
    model.options = RecordOptions(
      mic: true, system: true, cursor: true, countdown: 3, fps: 60, format: .gif,
      gifPreset: .high, masks: [FilmMask(rect: FilmMask.unit)])
    model.availableMics = [
      AudioInputDevice(id: "m1", name: "Built-in Mic"),
      AudioInputDevice(id: "m2", name: "AirPods Pro"),
    ]
    model.received = [.microphone, .system]
    model.audioLevels = [.microphone: 0.72, .system: 0.55]

    for width in [600.0, 740.0, 1440.0] {
      let visible = CGRect(x: 0, y: 0, width: width, height: 900)
      let barFrame = RecordingLayout.toolbar(
        target: CGRect(x: 80, y: 200, width: 420, height: 300), visible: visible)
      let setup = NSHostingView(
        rootView: RecordingSetup(model: model, name: "区域录屏", compact: barFrame.width < 800))
      let size = setup.fittingSize
      XCTAssertLessThanOrEqual(size.width, barFrame.width, "Setup overflowed at screen width \(width)")
      XCTAssertLessThanOrEqual(size.height, barFrame.height)
    }

    let controls = NSHostingView(rootView: FilmControls(model: model))
    let controlSize = controls.fittingSize
    XCTAssertLessThanOrEqual(controlSize.width, 460)
    XCTAssertLessThanOrEqual(controlSize.height, 68)
  }

  func testAspectRatioPresetAndCustomDimensionsResizeRecordingCrop() throws {
    _ = NSApplication.shared
    let screen = try XCTUnwrap(NSScreen.main)
    let app = SafeShotApp()
    let model = MovieController(
      owner: app, shade: RecordingShade(present: { XCTAssertFalse($0.isVisible) }))
    defer { model.endReview() }
    let canvas = try CanvasView(Raster(1600, 1000).image(), scale: 2)
    let panel = ShotPanel(CGRect(origin: screen.frame.origin, size: canvas.bounds.size))
    panel.contentView = canvas
    canvas.crop = CGRect(x: 100, y: 80, width: 320, height: 240)
    app.presentShot = { panel, _ in XCTAssertFalse(panel.isVisible) }
    model.prepareRegion(
      canvas.crop, on: screen, filter: .init(), canvas: canvas, panel: panel)

    model.applyAspectPreset(.r16x9)
    XCTAssertEqual(model.aspectPreset, .r16x9)
    XCTAssertEqual(canvas.lockedAspectRatio ?? 0, 16.0 / 9.0, accuracy: 0.001)
    let area16x9 = try XCTUnwrap(model.target?.area)
    XCTAssertEqual(area16x9.width / area16x9.height, 16.0 / 9.0, accuracy: 0.04)

    model.applyAspectPreset(.r9x16)
    let area9x16 = try XCTUnwrap(model.target?.area)
    XCTAssertEqual(area9x16.width / area9x16.height, 9.0 / 16.0, accuracy: 0.04)

    model.applyCustomDimensions(pixelWidth: 800, pixelHeight: 600)
    XCTAssertEqual(model.target?.width, 800)
    XCTAssertEqual(model.target?.height, 600)
  }

  func testAudioLevelRMSCalculation() throws {
    let silent = try FilmTests.sample(0, frequency: 0)
    let loud = try FilmTests.sample(0, frequency: 440)
    XCTAssertLessThan(AudioInputMonitor.rmsLevel(of: silent), 0.05)
    XCTAssertGreaterThan(AudioInputMonitor.rmsLevel(of: loud), 0.4)
  }
}
