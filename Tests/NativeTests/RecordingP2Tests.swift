import AVFoundation
import AppKit
import CoreImage
import SwiftUI
import XCTest

@testable import SafeShot

final class RecordingP2Tests: XCTestCase {

  private func makeSyntheticVideo(
    in folder: URL, size: CGSize = CGSize(width: 320, height: 180),
    duration: Double = 3.0, fps: Int = 10
  ) async throws -> URL {
    let url = folder.appendingPathComponent("capture.mov")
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
    let ci = CIImage(color: CIColor(red: 0.15, green: 0.20, blue: 0.30))
      .cropped(to: CGRect(origin: .zero, size: size))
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

  func testRecordingEventsJSONRoundTrip() throws {
    let temp = FileManager.default.temporaryDirectory.appendingPathComponent(
      "events-\(UUID().uuidString).json")
    defer { try? FileManager.default.removeItem(at: temp) }

    let events = RecordingEvents(
      samples: [
        CursorSample(t: 0.0, x: 0.2, y: 0.3, kind: .arrow),
        CursorSample(t: 0.5, x: 0.6, y: 0.7, kind: .pointingHand),
      ],
      clicks: [ClickEvent(t: 0.5, releaseT: 0.62, x: 0.6, y: 0.7, button: .left)],
      keystrokes: [KeystrokeEvent(t: 1.0, endT: 1.8, label: "⌘K")]
    )
    try events.save(to: temp)
    let loaded = try RecordingEvents.load(from: temp)
    XCTAssertEqual(loaded, events)
  }

  func testCursorTrajectorySmoothingAnchorsClicksAndAutoHidesIdle() {
    var samples = [CursorSample]()
    for i in 0...70 {
      let t = Double(i) * 0.05
      let jitter = (i % 2 == 0 ? 0.03 : -0.03)
      // Move smoothly to x=0.8 during 0...1.0s, click at 0.5s at (0.4, 0.5), then stay still until 3.5s
      if t <= 1.0 {
        let base = t * 0.8
        let x = abs(t - 0.5) < 0.001 ? 0.4 : base + jitter
        samples.append(CursorSample(t: t, x: x, y: 0.5, kind: .arrow))
      } else {
        samples.append(CursorSample(t: t, x: 0.8, y: 0.5, kind: .arrow))
      }
    }
    let click = ClickEvent(t: 0.5, releaseT: 0.65, x: 0.4, y: 0.5, button: .left)
    let events = RecordingEvents(samples: samples, clicks: [click])
    var settings = CursorSettings()
    settings.smoothing = 0.8
    settings.autoHideIdle = true

    let traj = CursorTrajectory(events: events, settings: settings)
    let atClick = traj.evaluate(at: 0.5)!
    XCTAssertEqual(atClick.x, 0.4, accuracy: 0.005, "Click coordinate must stay anchored")
    XCTAssertEqual(atClick.pressScale, 0.82, accuracy: 0.01, "Click must trigger press bounce")
    XCTAssertEqual(atClick.alpha, 1.0, accuracy: 0.01)

    let afterIdle = traj.evaluate(at: 3.4)!
    XCTAssertLessThan(afterIdle.alpha, 0.1, "Idle cursor should auto-hide after 1.6s")
  }

  func testSmartZoomEdgeClampingAndAutoGenerate() throws {
    let events = RecordingEvents(
      samples: [CursorSample(t: 1.0, x: 0.02, y: 0.02, kind: .arrow)],
      clicks: [
        ClickEvent(t: 0.6, releaseT: 0.7, x: 0.02, y: 0.02, button: .left),
        ClickEvent(t: 1.0, releaseT: 1.1, x: 0.05, y: 0.05, button: .left),
        ClickEvent(t: 5.2, releaseT: 5.3, x: 0.95, y: 0.95, button: .left),
      ]
    )
    var edits = FilmEdits(duration: 6.0, audio: [])
    _ = try edits.split(at: 2.0)
    try edits.setSpeed(2.0, forSegment: 1) // total duration now 4.0s

    let zooms = SmartZoomEvaluator.autoGenerate(from: events, edits: edits, scale: 2.0)
    XCTAssertEqual(zooms.count, 2, "Nearby clicks should merge into 1 cluster, far click into 2nd")
    XCTAssertLessThanOrEqual(zooms.last!.end, edits.duration + 0.001)

    let manualSeg = ZoomSegment(start: 0.0, end: 2.0, scale: 2.0, mode: .manual(x: 0.0, y: 0.0))
    let eval = SmartZoomEvaluator(segments: [manualSeg], edits: edits, trajectory: nil)
    let mid = eval.state(at: 1.0)
    XCTAssertEqual(mid.scale, 2.0, accuracy: 0.01)
    XCTAssertGreaterThanOrEqual(mid.centerX, 0.25 - 0.001, "Must clamp X to avoid black borders")
    XCTAssertGreaterThanOrEqual(mid.centerY, 0.25 - 0.001, "Must clamp Y to avoid black borders")
  }

  func testZoomSegmentsRemapAcrossTrimAndSpeed() throws {
    var edits = FilmEdits(duration: 6.0, audio: [])
    edits.addZoom(ZoomSegment(start: 3.0, end: 5.0, scale: 2.0, mode: .followCursor))
    // Keep [2.0, 6.0] -> zoom at source [3.0, 5.0] should shift to output [1.0, 3.0]
    try edits.apply(2.0, 6.0, keep: true)
    XCTAssertEqual(edits.zooms.count, 1)
    XCTAssertEqual(edits.zooms[0].start, 1.0, accuracy: 0.01)
    XCTAssertEqual(edits.zooms[0].end, 3.0, accuracy: 0.01)

    // Speed up entire kept clip to 2.0x -> zoom should compress to [0.5, 1.5]
    try edits.setSpeed(2.0, forSegment: 0)
    XCTAssertEqual(edits.zooms.count, 1)
    XCTAssertEqual(edits.zooms[0].start, 0.5, accuracy: 0.01)
    XCTAssertEqual(edits.zooms[0].end, 1.5, accuracy: 0.01)
  }

  func testFullP2MixAndExportWithCursorZoomAndBackground() async throws {
    let ws = try MovieWorkspace()
    _ = try await makeSyntheticVideo(in: ws.folder, duration: 2.0, fps: 10)
    let events = RecordingEvents(
      samples: [
        CursorSample(t: 0.0, x: 0.2, y: 0.2, kind: .arrow),
        CursorSample(t: 1.0, x: 0.5, y: 0.5, kind: .pointingHand),
        CursorSample(t: 2.0, x: 0.8, y: 0.8, kind: .arrow),
      ],
      clicks: [ClickEvent(t: 1.0, releaseT: 1.15, x: 0.5, y: 0.5, button: .left)]
    )
    let take = FilmTake(workspace: ws, audio: [], warnings: [], fps: 10, shields: 0, events: events)

    var edits = FilmEdits(duration: 2.0, audio: [])
    edits.cursor.enabled = true
    edits.cursor.scale = 1.6
    edits.cursor.showClicks = true
    edits.zooms = [ZoomSegment(start: 0.5, end: 1.5, scale: 2.0, mode: .followCursor)]
    edits.frameStyle.background = .gradient(2)

    let mix = try await FilmMix.make(take, edits)
    let outURL = ws.folder.appendingPathComponent("out-p2.mp4")
    try await mix.export(to: outURL) { _ in }
    XCTAssertTrue(FileManager.default.fileExists(atPath: outURL.path))
  }

  @MainActor
  func testStudioViewFitsMinSizeWithP2Tracks() async throws {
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
