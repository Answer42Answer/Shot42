import AppKit
import SwiftUI
import WebKit
import XCTest

@testable import SafeShot

// Offscreen document content, including a proportional font and large blank margins.
@MainActor final class ScrollingTextTests: XCTestCase {
  let w = 920
  let h = 640

  private func document() throws -> CGImage {
    let r = try Raster(w, h * 4)
    let context = r.context
    context.setFillColor(gray: 1, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: r.w, height: r.h))
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
    for i in 0..<80 {
      let word = ["Islands", "Paris", "Harbour", "Northwind", "Hill", "Seattle", "Shenzhen"][i % 7]
      let line = "\(i * 147 % 997)  \(word)   第 \(i + 1) 段  ·  阅读记录  \(i * 71 % 97) km"
      (line as NSString).draw(
        at: CGPoint(x: 196 + i * 19 % 67, y: r.h - (i + 1) * 32),
        withAttributes: [
          .font: NSFont.systemFont(ofSize: i % 4 == 0 ? 19 : 16),
          .foregroundColor: NSColor(white: 0.15, alpha: 1),
        ])
    }
    context.flush()
    return try r.image()
  }

  private func sample(
    _ page: CGImage, _ offset: Int, indicator: Bool = false, chrome: Bool = false,
    blend: CGFloat = 0, hover: Bool = false
  ) throws -> CGImage {
    let r = try Raster(w, h)
    let c = r.context
    func draw(_ y: Int) throws {
      let crop = try XCTUnwrap(page.cropping(to: CGRect(x: 0, y: y, width: w, height: h)))
      c.draw(crop, in: CGRect(x: 0, y: 0, width: w, height: h))
    }
    try draw(offset)
    if blend > 0 {
      c.setAlpha(blend)
      try draw(offset + 1)
      c.setAlpha(1)
    }
    if chrome {
      c.setFillColor(gray: 0.91, alpha: 1)
      c.fill(CGRect(x: 0, y: 0, width: 174, height: h))
      c.fill(CGRect(x: 0, y: h - 112, width: w, height: 112))
      c.fill(CGRect(x: 0, y: 0, width: w, height: 41))
      c.setFillColor(gray: 0.23, alpha: 1)
      for y in stride(from: 61, to: h - 126, by: 35) {
        c.fill(CGRect(x: 28, y: y, width: 85 + y % 31, height: 12))
      }
    }
    if indicator {
      c.setFillColor(gray: 0.32, alpha: 1)
      c.fill(CGRect(x: w - 12, y: h - 205 - offset / 5, width: 9, height: 161))
    }
    if hover {
      c.setFillColor(gray: 0.91, alpha: 1)
      c.fill(CGRect(x: 576, y: 267, width: 66, height: 26))
    }
    return try r.image()
  }

  func testScrollingDocumentWithOverlayIndicatorAndTextRedraw() async throws {
    _ = NSApplication.shared
    let page = try document()
    let initial = try sample(page, 0)
    for (y, blend) in [(17, 0.0), (166, 0.18), (212, 0.35), (305, 0.12), (430, 0.0)] {
      let s = try Stitcher(initial)
      let frame = try sample(page, y, indicator: true, blend: blend, hover: true)
      let start = hostSeconds()
      let found = try s.add(frame)
      print("TEXT scroll expected \(y), got \(found) in \((hostSeconds()-start)*1000) ms")
      XCTAssertEqual(found, y)
    }
    let stable = try Stitcher(initial)
    XCTAssertEqual(try stable.add(sample(page, 0, indicator: true, hover: true)), 0)
    XCTAssertEqual(try stable.add(sample(page, 211)), 211)
    XCTAssertEqual(try stable.add(sample(page, 120)), -1)
    XCTAssertEqual(try stable.add(sample(page, 1300)), -1)
    XCTAssertEqual(try stable.add(sample(page, 382)), 171)
  }

  func testContinuousSmallStepsAndInertia() async throws {
    _ = NSApplication.shared
    let page = try document()
    let s = try Stitcher(sample(page, 0))
    var y = 0
    for (i, step) in [1, 3, 19, 32, 65, 96, 144, 220, 352, 263, 189, 95, 32, 9, 2].enumerated() {
      y += step
      let next = try sample(
        page, y, indicator: true, blend: [0.12, 0.26, 0.07][i % 3], hover: i == 4)
      XCTAssertEqual(try s.add(next), step, "step \(i) at \(y)")
    }
    XCTAssertEqual(s.height, h + y)
  }

  func testRetinaSelectionStaysPixelAligned() async throws {
    _ = NSApplication.shared
    let page = try document()
    let bounds = CGRect(x: 59.5, y: 77.5, width: 359.5, height: 266)
    let plan = ScrollRegion(bounds, scale: 2)
    XCTAssertEqual(plan.points, CGRect(x: 59, y: 77, width: 360, height: 267))
    let rect = bounds.applying(.init(scaleX: 2, y: 2))
    let initial = try XCTUnwrap(page.cropping(to: rect))
    let s = try Stitcher(initial)
    let capture = plan.points.applying(.init(scaleX: 2, y: 2))
    var previous = 0
    for offset in [0, 96, 221, 384] {
      let frame = try plan.trim(
        XCTUnwrap(page.cropping(to: capture.offsetBy(dx: 0, dy: CGFloat(offset)))))
      XCTAssertEqual(frame.width, initial.width)
      XCTAssertEqual(frame.height, initial.height)
      XCTAssertEqual(try s.add(frame), offset - previous, "offset \(offset)")
      previous = offset
    }
    let merged = try Raster(s.finish())
    let expected = try Raster(
      XCTUnwrap(
        page.cropping(
          to: CGRect(
            origin: rect.origin, size: CGSize(width: initial.width, height: initial.height + 384))))
    )
    XCTAssertEqual(merged.h, expected.h)
    if merged.h == expected.h {
      XCTAssertEqual(memcmp(merged.bytes, expected.bytes, expected.h * expected.w * 4), 0)
    }
  }

  func testTransientMismatchDoesNotWarnAndPersistentLossCanRecover() async throws {
    let model = ProgressModel()
    let worker = ScrollWorker()
    let page = try document()
    let initial = try sample(page, 0)
    model.receive(try await worker.accept(initial), at: 0)
    let thumb = model.thumbnail
    XCTAssertTrue(model.ready)
    let missed = try await worker.accept(sample(page, 1200))
    XCTAssertEqual(missed.delta, -1)
    XCTAssertNil(missed.thumbnail)
    model.receive(missed, at: 0.1)
    XCTAssertFalse(model.problem)
    model.receive(missed, at: 0.7)
    XCTAssertTrue(model.problem)
    XCTAssertTrue(model.thumbnail === thumb)
    model.receive(try await worker.accept(sample(page, 160)), at: 0.8)
    XCTAssertFalse(model.problem)
    XCTAssertTrue(model.summary.contains("800 px"))
    let recovered = try await worker.finish()
    XCTAssertEqual(recovered?.height, 800)
  }

  #if DEBUG
    // Use WebKit's own rendering and scroll offsets. The test window is never
    // ordered in, no external page is loaded and no desktop pixels are read.
    func testWebKitBodySelectionOffscreen() async throws {
      _ = NSApplication.shared
      let config = WKWebViewConfiguration()
      config.websiteDataStore = .nonPersistent()
      let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 850, height: 610), configuration: config)
      let panel = NSWindow(
        contentRect: web.frame, styleMask: [.borderless], backing: .buffered, defer: false)
      panel.contentView = web
      defer {
        XCTAssertFalse(panel.isVisible)
        web.stopLoading()
        panel.contentView = nil
      }
      web.loadHTMLString(WebReview.html, baseURL: nil)
      try await Task.sleep(for: .milliseconds(120))
      for _ in 0..<100 where web.isLoading {
        try await Task.sleep(for: .milliseconds(40))
      }
      let height = try await web.evaluateJavaScript("document.documentElement.scrollHeight")
      XCTAssertGreaterThan(try XCTUnwrap(height as? Int), 2100)
      let cfg = WKSnapshotConfiguration()
      cfg.rect = CGRect(x: 31, y: 75, width: 782, height: 472)
      var stitch: Stitcher?
      var previous = 0
      for offset in [0, 28, 143, 310, 310, 562, 875, 913] {
        let y = try await web.evaluateJavaScript("window.scrollTo(0, \(offset)); window.scrollY")
        XCTAssertEqual(y as? Int, offset)
        try await Task.sleep(for: .milliseconds(60))
        let snap = try await web.takeSnapshot(configuration: cfg)
        let frame = try XCTUnwrap(snap.cgImage(forProposedRect: nil, context: nil, hints: nil))
        let scale = frame.height / 472
        XCTAssertEqual(frame.height, scale * 472)
        XCTAssertGreaterThan(scale, 0)
        if let stitch {
          let delta = try stitch.add(frame)
          print("WEB body \(offset), expected \((offset-previous)*scale), received \(delta)")
          XCTAssertEqual(delta, (offset - previous) * scale)
          XCTAssertEqual(stitch.height, frame.height + offset * scale)
        } else {
          stitch = try Stitcher(frame)
        }
        previous = offset
      }
    }
  #endif

  func testScrollingColumnBesideFixedNavigation() async throws {
    _ = NSApplication.shared
    let page = try document()
    let s = try Stitcher(sample(page, 0, chrome: true))
    var last = 0
    for y in [65, 157, 321, 542, 608, 803] {
      let delta = try s.add(sample(page, y, indicator: true, chrome: true))
      XCTAssertEqual(delta, y - last)
      last = y
    }
    let output = try Raster(s.finish())
    XCTAssertEqual(output.h, h + last)
    guard output.h == h + last else { return }
    let expected = try Raster(page)
    for y in 112..<(output.h - 41) {
      let index = 4 * (w * y + 174)
      XCTAssertEqual(memcmp(output.bytes + index, expected.bytes + index, (w - 200) * 4), 0)
    }
  }

  func testRetinaWebpageStickyChromeFloatingButtonLargeJumpsAndBounce() async throws {
    _ = NSApplication.shared
    let rw = 640
    let rh = 720
    let docH = 3600
    let page = try Raster(rw, docH)
    let ctx = page.context
    ctx.setFillColor(red: 0.97, green: 0.98, blue: 0.99, alpha: 1)
    ctx.fill(CGRect(x: 0, y: 0, width: rw, height: docH))
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
    // Smooth cards, gradients, and large Retina headings that previously triggered d +/- 1 self-rejection.
    for i in 0..<28 {
      let cardY = docH - (i + 1) * 124
      let hue = CGFloat((i * 47) % 360) / 360.0
      ctx.setFillColor(NSColor(hue: hue, saturation: 0.28, brightness: 0.96, alpha: 1).cgColor)
      ctx.fill(CGRect(x: 42, y: cardY + 12, width: rw - 84, height: 100))
      ctx.setFillColor(NSColor(hue: hue, saturation: 0.55, brightness: 0.65, alpha: 1).cgColor)
      ctx.fill(CGRect(x: 56, y: cardY + 26, width: 120 + (i * 29) % 140, height: 16))
      let heading = "Article #\(i + 101) — \(["SwiftUI", "WebKit", "Metal", "CoreGraphics", "Capture"][i % 5])"
      (heading as NSString).draw(
        at: CGPoint(x: 56, y: cardY + 56),
        withAttributes: [
          .font: NSFont.systemFont(ofSize: 28, weight: .bold),
          .foregroundColor: NSColor(white: 0.12, alpha: 1),
        ])
    }
    NSGraphicsContext.restoreGraphicsState()
    ctx.flush()
    let docImg = try page.image()

    let topChrome = 252  // 35% of rh (browser tabs + address bar + sticky navbar)
    let botChrome = 64   // ~9% sticky footer
    func webFrame(_ offset: Int, spinnerTick: Int) throws -> CGImage {
      let r = try Raster(rw, rh)
      let c = r.context
      let crop = try XCTUnwrap(docImg.cropping(to: CGRect(x: 0, y: offset, width: rw, height: rh)))
      c.draw(crop, in: CGRect(x: 0, y: 0, width: rw, height: rh))
      // Textured sticky top header (in CG coordinates, top is y = rh - topChrome ..< rh).
      c.setFillColor(red: 0.16, green: 0.18, blue: 0.24, alpha: 1)
      c.fill(CGRect(x: 0, y: rh - topChrome, width: rw, height: topChrome))
      c.setFillColor(red: 0.92, green: 0.94, blue: 0.98, alpha: 1)
      for k in 0..<6 {
        c.fill(CGRect(x: 36 + k * 96, y: rh - topChrome + 28, width: 64, height: 18))
        c.fill(CGRect(x: 36 + k * 96, y: rh - 76, width: 72, height: 14))
      }
      // Animated tab loading spinner near the very top.
      c.setFillColor(
        red: spinnerTick % 2 == 0 ? 0.25 : 0.95,
        green: spinnerTick % 2 == 0 ? 0.65 : 0.35,
        blue: 0.95, alpha: 1)
      c.fill(CGRect(x: 24 + (spinnerTick % 3) * 18, y: rh - 26, width: 32, height: 12))
      // Textured sticky bottom bar.
      c.setFillColor(red: 0.93, green: 0.94, blue: 0.96, alpha: 1)
      c.fill(CGRect(x: 0, y: 0, width: rw, height: botChrome))
      c.setFillColor(red: 0.28, green: 0.32, blue: 0.40, alpha: 1)
      for k in 0..<4 {
        c.fill(CGRect(x: 60 + k * 140, y: 22, width: 68, height: 16))
      }
      // Floating bottom-right chat widget inside scrollable viewport.
      c.setFillColor(red: 0.32, green: 0.28, blue: 0.88, alpha: 1)
      c.fillEllipse(in: CGRect(x: rw - 92, y: botChrome + 24, width: 56, height: 56))
      c.setFillColor(gray: 1, alpha: 1)
      c.fill(CGRect(x: rw - 76, y: botChrome + 46, width: 24, height: 12))
      return try r.image()
    }

    let model = ProgressModel()
    let worker = ScrollWorker()
    let f0 = try webFrame(0, spinnerTick: 0)
    model.receive(try await worker.accept(f0), at: 0.0)
    XCTAssertTrue(model.ready)

    // Casual webpage scroll: big jump (260px on 404px scrollable viewport = 64%),
    // medium jump, tiny inertia steps (3px, 5px), and macOS bottom rubber-band bounce (-32px).
    var t: TimeInterval = 0.1
    for (idx, offset) in [260, 510, 513, 518, 790].enumerated() {
      let update = try await worker.accept(try webFrame(offset, spinnerTick: idx + 1))
      model.receive(update, at: t)
      XCTAssertGreaterThan(update.delta, 0, "step \(idx) at offset \(offset)")
      XCTAssertFalse(model.problem)
      t += 0.1
    }

    // Rubber-band upward bounce at bottom of webpage should report rewound and NEVER warn.
    for bounceIdx in 0..<8 {
      let bounced = try await worker.accept(try webFrame(758, spinnerTick: bounceIdx + 10))
      XCTAssertTrue(bounced.rewound)
      XCTAssertEqual(bounced.delta, 0)
      model.receive(bounced, at: t)
      XCTAssertFalse(model.problem)
      t += 0.12
    }

    // Resume scrolling further down after bounce.
    let resumed = try await worker.accept(try webFrame(920, spinnerTick: 20))
    XCTAssertEqual(resumed.delta, 130)
    XCTAssertFalse(resumed.rewound)
    let finished = try await worker.finish()
    let output = try XCTUnwrap(finished)
    XCTAssertEqual(output.height, rh + 920)
  }

  func testScrollWorkerBatchBridgesFastSwipeAcrossViewport() async throws {
    _ = NSApplication.shared
    let page = try document()
    let worker = ScrollWorker()
    _ = try await worker.accept(try sample(page, 0))
    // Total burst shift is 900px (> h = 640px), so the newest frame alone has zero overlap with 0.
    // acceptBatch must bridge through the intermediate frames without losing tracking.
    let burst = try [220, 450, 680, 900].map { try sample(page, $0) }
    let batchUpdate = try await worker.acceptBatch(burst, at: 0.2)
    let update = try XCTUnwrap(batchUpdate)
    XCTAssertEqual(update.delta, 900)
    XCTAssertFalse(update.rewound)
    let finished = try await worker.finish()
    let output = try XCTUnwrap(finished)
    XCTAssertEqual(output.height, h + 900)
  }

  func testDirectScrollModeSeedsFirstFrameWithoutBackButton() async throws {
    _ = NSApplication.shared
    let screen = try XCTUnwrap(NSScreen.main)
    let app = SafeShotApp()
    defer {
      app.scrolling?.end(false)
      app.closeCapture()
    }
    app.presentShot = { panel, _ in XCTAssertFalse(panel.isVisible) }
    let r = try Raster(800, 600)
    r.context.setFillColor(gray: 0.9, alpha: 1)
    r.context.fill(CGRect(x: 0, y: 0, width: 800, height: 600))
    let img = try r.image()
    let canvas = CanvasView(img, scale: 2)
    canvas.wantLong = true
    let panel = ShotPanel(CGRect(origin: screen.visibleFrame.origin, size: canvas.bounds.size))
    panel.contentView = canvas
    app.panels = [panel]
    var polls = 0
    app.connect(canvas) { area in
      ScrollSource(screen: screen, area: area) {
        polls += 1
        return try Raster.render(img, crop: area, scale: 2, marks: [])
      }
    }
    canvas.crop = CGRect(x: 40, y: 40, width: 220, height: 180)
    canvas.output?(.scroll)
    let session = try XCTUnwrap(app.scrolling)
    let bar = try XCTUnwrap(session.panel.contentView as? NSHostingView<ScrollBarView>)
    XCTAssertNil(bar.rootView.backTitle)
    for _ in 0..<50 where !session.status.ready { try await Task.sleep(for: .milliseconds(10)) }
    XCTAssertTrue(session.status.ready)
    XCTAssertEqual(polls, 0)
  }
}
