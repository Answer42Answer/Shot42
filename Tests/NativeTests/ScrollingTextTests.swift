import AppKit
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
}
