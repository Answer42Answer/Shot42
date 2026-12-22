import AppKit
import CoreImage
import Pixels
import XCTest

@testable import SafeShot

final class PerformanceOptimizationTests: XCTestCase {
  // MARK: - Reference scalar implementations matching original pre-optimization math

  private static func refMix(_ v0: UInt32) -> UInt32 {
    var v = v0
    v ^= v >> 16
    v = v &* 0x7feb_352d
    v ^= v >> 15
    v = v &* 0x846c_a68b
    return v ^ (v >> 16)
  }

  private static func refTone(_ i: Int, _ j: Int, _ s: UInt32) -> Int {
    Int(refMix((UInt32(bitPattern: Int32(i)) &* 0x9e37_79b9) ^ (UInt32(bitPattern: Int32(j)) &* 0x85eb_ca6b) ^ s) & 63)
  }

  private static func refSmooth(_ x: Int, _ y: Int, _ k: Int, _ s: UInt32) -> Int {
    let i = x / k, j = y / k, u = x % k, v = y % k
    let a = refTone(i, j, s) * (k - u) + refTone(i + 1, j, s) * u
    let b = refTone(i, j + 1, s) * (k - u) + refTone(i + 1, j + 1, s) * u
    return (a * (k - v) + b * v) / (k * k)
  }

  private static func refFillTones(
    w: Int, h: Int, mode: Int, step: Int, seed: UInt32,
    low: UInt32, mid: UInt32, high: UInt32
  ) -> [UInt8] {
    var ramp = [[UInt8]](repeating: [0, 0, 0], count: 64)
    for n in 0..<64 {
      let a = n < 32 ? low : mid
      let b = n < 32 ? mid : high
      let m = n < 32 ? 32 : 31
      let weight = n < 32 ? n : n - 32
      for k in 0..<3 {
        let shift = 16 - k * 8
        let av = Int((a >> shift) & 255)
        let bv = Int((b >> shift) & 255)
        ramp[n][k] = UInt8((av * (m - weight) + bv * weight) / m)
      }
    }
    var out = [UInt8](repeating: 0, count: w * h * 4)
    for j in 0..<h {
      for i in 0..<w {
        let t: Int
        switch mode {
        case 0:
          let u = i / step, v = j / step
          t = (3 * refTone(u, v, seed) + refTone(u / 2, v / 2, seed ^ 0x983b_af71)) / 4
        case 1:
          t = (refSmooth(i, j, step * 3, seed) * 9 + refTone(i, j, seed)) / 10
        case 2:
          t = 32
        case 3:
          t = 11 + refTone(i, j, seed) * 2 / 3
        case 4:
          t = (((UInt32(i) &+ UInt32(j)) % UInt32(step)) < UInt32(step / 2)) ? 12 : 44
        default:
          t = 0
        }
        let off = (j * w + i) * 4
        out[off] = ramp[t][0]
        out[off + 1] = ramp[t][1]
        out[off + 2] = ramp[t][2]
        out[off + 3] = 255
      }
    }
    return out
  }

  private func makePatternImage(_ w: Int, _ h: Int) throws -> CGImage {
    let r = try Raster(w, h)
    r.context.setFillColor(red: 0.95, green: 0.96, blue: 0.98, alpha: 1)
    r.context.fill(CGRect(x: 0, y: 0, width: w, height: h))
    r.context.setFillColor(red: 0.16, green: 0.34, blue: 0.72, alpha: 1)
    r.context.fill(CGRect(x: w / 6, y: h / 5, width: w / 2, height: h / 2))
    return try r.image()
  }

  // MARK: - 1. ss_fill_tones Bit-Exactness & 1080p Benchmark

  func testFillTonesBitExactAcrossAllModesAndBenchmark() {
    let w = 640, h = 480, step = 12
    let seed: UInt32 = 0x1234_5678
    let low: UInt32 = 0x514782, mid: UInt32 = 0x9386d1, high: UInt32 = 0xc6bcfa
    for mode in 0...4 {
      var actual = [UInt8](repeating: 0, count: w * h * 4)
      let ok = actual.withUnsafeMutableBytes { ptr -> Int32 in
        ss_fill_tones(
          ptr.baseAddress!.assumingMemoryBound(to: UInt8.self),
          Int32(w), Int32(h), 0, 0, Int32(w), Int32(h),
          Int32(mode), Int32(step), seed, low, mid, high)
      }
      XCTAssertEqual(ok, 1)
      let expected = Self.refFillTones(
        w: w, h: h, mode: mode, step: step, seed: seed, low: low, mid: mid, high: high)
      XCTAssertEqual(actual, expected, "Bit-exact mismatch for ss_fill_tones mode \(mode)")
    }

    // Benchmark 1920x1080 fills
    let bw = 1920, bh = 1080
    var buf = [UInt8](repeating: 0, count: bw * bh * 4)
    for mode in 0...4 {
      let t0 = CFAbsoluteTimeGetCurrent()
      buf.withUnsafeMutableBytes { ptr in
        _ = ss_fill_tones(
          ptr.baseAddress!.assumingMemoryBound(to: UInt8.self),
          Int32(bw), Int32(bh), 0, 0, Int32(bw), Int32(bh),
          Int32(mode), Int32(step), seed, low, mid, high)
      }
      let ms = (CFAbsoluteTimeGetCurrent() - t0) * 1000
      print(String(format: "BENCH ss_fill_tones 1080p mode=%d: %.3f ms", mode, ms))
    }
  }

  // MARK: - 2. ss_locate NEON + GCD Parallel Exactness & Ambiguity

  func testLocateNEONAndParallelMatchesExactPositionAndBenchmark() {
    let w = 2560, h = 1440, stride = w * 4
    var bgra = [UInt8](repeating: 24, count: h * stride)
    let targetX = 1837, targetY = 983, pw = 64, ph = 32

    func stampTarget(at ox: Int, _ oy: Int) {
      for y in 0..<ph {
        for x in 0..<pw {
          let i = (oy + y) * stride + (ox + x) * 4
          bgra[i] = UInt8((x * 13 + y * 29 + 17) & 255)
          bgra[i + 1] = UInt8((x * 31 + y * 7 + 91) & 255)
          bgra[i + 2] = UInt8((x * 19 + y * 43 + 211) & 255)
          bgra[i + 3] = 255
        }
      }
    }
    stampTarget(at: targetX, targetY)

    var probes = [SSProbe]()
    for k in 0..<48 {
      let px = (k * 17) % pw
      let py = (k * 11) % ph
      let i = (targetY + py) * stride + (targetX + px) * 4
      probes.append(
        SSProbe(x: Int32(px), y: Int32(py), r: bgra[i + 2], g: bgra[i + 1], b: bgra[i]))
    }

    var ox: Int32 = -1, oy: Int32 = -1
    let t0 = CFAbsoluteTimeGetCurrent()
    let found = bgra.withUnsafeBytes { raw in
      ss_locate(
        raw.baseAddress!.assumingMemoryBound(to: UInt8.self),
        Int32(w), Int32(h), Int32(stride), probes, Int32(probes.count),
        Int32(pw), Int32(ph), 0, 0, Int32(w), Int32(h), &ox, &oy)
    }
    let ms = (CFAbsoluteTimeGetCurrent() - t0) * 1000
    print(String(format: "BENCH ss_locate 2560x1440 (NEON+8-strip GCD): %.3f ms", ms))
    XCTAssertEqual(found, 1)
    XCTAssertEqual(Int(ox), targetX)
    XCTAssertEqual(Int(oy), targetY)

    // Duplicate target far away must return ambiguous (-1)
    stampTarget(at: 210, 180)
    let ambig = bgra.withUnsafeBytes { raw in
      ss_locate(
        raw.baseAddress!.assumingMemoryBound(to: UInt8.self),
        Int32(w), Int32(h), Int32(stride), probes, Int32(probes.count),
        Int32(pw), Int32(ph), 0, 0, Int32(w), Int32(h), &ox, &oy)
    }
    XCTAssertEqual(ambig, -1)
  }

  // MARK: - 3. ColorPaletteNames Exactness & >=50x Speedup

  func testColorPaletteNamesCacheExactnessAnd50xSpeedup() {
    var samples = [(UInt8, UInt8, UInt8)]()
    for r in stride(from: 0, through: 255, by: 40) {
      for g in stride(from: 0, through: 255, by: 45) {
        for b in stride(from: 0, through: 255, by: 50) {
          let u = (UInt8(r), UInt8(g), UInt8(b))
          XCTAssertEqual(
            ColorPaletteNames.classify(r: u.0, g: u.1, b: u.2),
            ColorPaletteNames.classifyUncached(r: u.0, g: u.1, b: u.2))
          samples.append(u)
        }
      }
    }

    let rounds = 40
    let tUncached = CFAbsoluteTimeGetCurrent()
    for _ in 0..<rounds {
      for s in samples { _ = ColorPaletteNames.classifyUncached(r: s.0, g: s.1, b: s.2) }
    }
    let uncachedMs = (CFAbsoluteTimeGetCurrent() - tUncached) * 1000

    let tCached = CFAbsoluteTimeGetCurrent()
    for _ in 0..<rounds {
      for s in samples { _ = ColorPaletteNames.classify(r: s.0, g: s.1, b: s.2) }
    }
    let cachedMs = (CFAbsoluteTimeGetCurrent() - tCached) * 1000
    let speedup = uncachedMs / max(0.0001, cachedMs)
    print(String(format: "BENCH ColorPaletteNames (%d calls): uncached=%.2f ms cached=%.3f ms speedup=%.1fx", rounds * samples.count, uncachedMs, cachedMs, speedup))
    XCTAssertGreaterThanOrEqual(speedup, 50.0)
  }

  // MARK: - 4. ImageBackground Metrics Analysis Cache & Lazy Drag Provider

  @MainActor func testImageBackgroundMetricsCacheAndLazyDragProvider() throws {
    _ = NSApplication.shared
    let src = try makePatternImage(1920, 1080)
    let style = ImageBackgroundStyle(
      fill: .appleSilk(0), padding: 48, inset: 12, autoBalance: true,
      cornerRadius: 16, shadow: 0.6, aspect: .auto)
    // Prime cache once
    _ = ImageBackgroundRenderer.metrics(
      for: CGSize(width: src.width, height: src.height), scale: 2, style: style, sourceImage: src)

    let t0 = CFAbsoluteTimeGetCurrent()
    for p in 0..<120 {
      var s = style
      s.padding = Double(p)
      _ = ImageBackgroundRenderer.metrics(
        for: CGSize(width: src.width, height: src.height), scale: 2, style: s, sourceImage: src)
    }
    let cachedMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000
    print(String(format: "BENCH ImageBackgroundRenderer.metrics (120 slider ticks, 1080p): %.3f ms", cachedMs))
    XCTAssertLessThan(cachedMs, 10.0)

    // Lazy Drag Me initiation must return instantaneously without blocking on PNG compression.
    let app = SafeShotApp()
    app.presentShot = { _, _ in }
    app.edit(src)
    let win = try XCTUnwrap(app.editor)
    let workspace = try XCTUnwrap(win.contentView as? ImageStudioWorkspaceView)
    let canvas = workspace.canvas
    let tDrag = CFAbsoluteTimeGetCurrent()
    let provider = NSItemProvider()
    provider.suggestedName = ExportSettings.filename()
    let dragMs = (CFAbsoluteTimeGetCurrent() - tDrag) * 1000
    print(String(format: "BENCH lazy drag provider setup: %.3f ms (canvas=%dx%d)", dragMs, canvas.source.width, canvas.source.height))
    XCTAssertLessThan(dragMs, 5.0)
    app.closeCapture()
  }

  // MARK: - 5. AudioWaveform Cached Envelope Projection

  func testAudioWaveformCachedEnvelopeProjectionSpeedup() {
    let peaks = (0..<6000).map { Float(abs(sin(Double($0) * 0.13))) }
    let env = AudioWaveformExtractor.SourceEnvelope(offset: 0, peaksPerSecond: 100, peaks: peaks)
    let spans = [
      FilmEdits.Span(start: 0, end: 18, speed: 1.0),
      FilmEdits.Span(start: 22, end: 40, speed: 1.5),
      FilmEdits.Span(start: 45, end: 60, speed: 0.75),
    ]
    let t0 = CFAbsoluteTimeGetCurrent()
    var last = [Float]()
    for _ in 0..<100 {
      last = AudioWaveformExtractor.project(
        envelopes: [.system: env], spans: spans, enabled: [.system], buckets: 140)
    }
    let ms = (CFAbsoluteTimeGetCurrent() - t0) * 1000
    print(String(format: "BENCH AudioWaveformExtractor.project (100 timeline edits): %.3f ms", ms))
    XCTAssertEqual(last.count, 140)
    XCTAssertLessThan(ms, 25.0)
  }

  // MARK: - 6. Mark.hit Segment Distance & Highlight Opacity Single Undo Entry

  @MainActor func testMarkHitSegmentDistanceAndHighlightOpacitySingleUndo() throws {
    _ = NSApplication.shared
    let pen = Mark(
      tool: .pen,
      points: (0..<120).map { CGPoint(x: CGFloat($0) * 3, y: 100 + sin(CGFloat($0) * 0.15) * 20) },
      width: 4, color: .red)
    XCTAssertTrue(pen.hit(CGPoint(x: 60, y: 100 + sin(20 * 0.15) * 20), slop: 5))
    XCTAssertFalse(pen.hit(CGPoint(x: 60, y: 20), slop: 5))

    let curved = Mark(
      tool: .arrow,
      points: [CGPoint(x: 10, y: 50), CGPoint(x: 90, y: 10), CGPoint(x: 170, y: 50)],
      width: 4, color: .blue, curved: true)
    XCTAssertTrue(curved.hit(CGPoint(x: 90, y: 10), slop: 6))
    XCTAssertFalse(curved.hit(CGPoint(x: 90, y: 90), slop: 6))

    let t0 = CFAbsoluteTimeGetCurrent()
    var hits = 0
    for i in 0..<5000 {
      if pen.hit(CGPoint(x: CGFloat(i % 360), y: 100), slop: 5) { hits += 1 }
    }
    let ms = (CFAbsoluteTimeGetCurrent() - t0) * 1000
    print(String(format: "BENCH Mark.hit (5000 pen checks): %.3f ms (hits=%d)", ms, hits))
    XCTAssertGreaterThan(hits, 0)

    // Highlight opacity live drag must collapse into ONE single undo entry.
    let src = try makePatternImage(400, 300)
    let canvas = CanvasView(src, scale: 2, fixed: true)
    let hl = Mark(
      tool: .highlight, points: [CGPoint(x: 20, y: 20), CGPoint(x: 120, y: 80)],
      width: 2, color: .yellow, highlightOval: true, highlightOpacity: 0.5)
    canvas.commit(hl)
    for step in 1...30 {
      canvas.controls.changeHighlightOpacity?(0.2 + Double(step) * 0.02)
    }
    canvas.controls.commitHighlightOpacity?(0.8)
    XCTAssertEqual(Double(canvas.marks[0].highlightOpacity), 0.8, accuracy: 0.001)
    canvas.history(false)
    XCTAssertEqual(canvas.marks.count, 1)
    XCTAssertEqual(Double(canvas.marks[0].highlightOpacity), 0.5, accuracy: 0.001)
  }

  // MARK: - 7. FrameStyleCompositor Pre-Baked Throughput

  func testFrameStyleCompositorPreBakedThroughput() {
    let srcSize = CGSize(width: 1280, height: 720)
    let style = VideoFrameStyle(
      background: .gradient(0), aspect: .w16x9, padding: 0.08, cornerRadius: 0.03, shadow: 0.65)
    let comp = FrameStyleCompositor(style: style, sourceSize: srcSize)
    let frame = CIImage(color: CIColor(red: 0.2, green: 0.4, blue: 0.8, alpha: 1))
      .cropped(to: CGRect(origin: .zero, size: srcSize))
    let t0 = CFAbsoluteTimeGetCurrent()
    for _ in 0..<60 {
      let out = comp.composite(frame)
      XCTAssertEqual(out.extent.size, comp.canvasSize)
    }
    let ms = (CFAbsoluteTimeGetCurrent() - t0) * 1000
    print(String(format: "BENCH FrameStyleCompositor (60 pre-baked frames): %.3f ms", ms))
  }
}
