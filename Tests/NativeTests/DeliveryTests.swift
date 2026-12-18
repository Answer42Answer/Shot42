import AppKit
import SwiftUI
import XCTest

@testable import SafeShot

final class DeliveryTests: XCTestCase {
  @MainActor func testAutomaticCopyAndPrivatePreview() async throws {
    let suite = "studio.safeshot.test." + UUID().uuidString
    let prefs = try XCTUnwrap(UserDefaults(suiteName: suite))
    let board = NSPasteboard.withUniqueName()
    defer {
      prefs.removePersistentDomain(forName: suite)
      board.releaseGlobally()
    }
    let image = try SafeImage(
      source: Raster(240, 120).image(),
      crop: CGRect(x: 11, y: 18, width: 83, height: 36), scale: 2, marks: [])
    let delivery = CaptureDelivery(prefs)
    XCTAssertEqual(delivery.corner, 3)
    XCTAssertTrue(delivery.preview)
    XCTAssertTrue(delivery.floating)
    XCTAssertEqual(try delivery.deliver(image, to: board), "已复制")
    XCTAssertEqual(board.data(forType: .png), image.png)
    prefs.set(false, forKey: "floatCapture")
    XCTAssertFalse(CaptureDelivery(prefs).floating)
    XCTAssertTrue(CaptureDelivery(prefs).preview)
    prefs.set(false, forKey: "preview")
    XCTAssertFalse(CaptureDelivery(prefs).preview)
    prefs.set(false, forKey: "autoCopy")
    let privateMode = CaptureDelivery(prefs)
    XCTAssertTrue(privateMode.floating)
    XCTAssertFalse(privateMode.preview)
    let count = board.changeCount
    XCTAssertEqual(try privateMode.deliver(image, to: board), "已截图")
    XCTAssertEqual(board.changeCount, count)
  }

  @MainActor func testPreviewEyeOpensEditorWithoutChangingThumbnailOrPNG() async throws {
    _ = NSApplication.shared
    let raster = try Raster(488, 252)
    raster.context.setFillColor(gray: 0.5, alpha: 1)
    raster.context.fill(CGRect(x: 0, y: 0, width: 488, height: 252))
    let safe = try SafeImage(
      source: raster.image(), crop: CGRect(x: 0, y: 0, width: 244, height: 126), scale: 2, marks: []
    )
    var actions = [String]()
    let card = QuickView(safe: safe, title: "已复制", perform: { actions.append($0) }, hover: { _ in })
    let thumbnail = card.thumbnail
    let host = NSHostingView(rootView: thumbnail)
    XCTAssertEqual(host.fittingSize, CGSize(width: 244, height: 126))
    let panel = ShotPanel(CGRect(origin: .zero, size: host.fittingSize))
    panel.contentView = host
    host.layoutSubtreeIfNeeded()
    let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
    host.cacheDisplay(in: host.bounds, to: bitmap)
    let pixels = try Raster(XCTUnwrap(bitmap.cgImage))
    // The eye should be visible over a flat image before the first hover.
    let row = (pixels.h / 2) * pixels.w
    let background = Int(pixels.bytes[4 * (row + pixels.w / 4)])
    let center = (pixels.w / 2 - 6)...(pixels.w / 2 + 6)
    XCTAssertTrue(center.contains { abs(Int(pixels.bytes[4 * (row + $0)]) - background) > 40 })
    XCTAssertTrue(actions.isEmpty)
    thumbnail.open()
    XCTAssertEqual(actions, ["edit"])
    XCTAssertEqual(thumbnail.safe.png, safe.png)
    XCTAssertFalse(panel.isVisible)
  }

  func testBorderlessLayoutOnOffsetScreenAndLongCapture() {
    let screen = CGRect(x: -1300, y: -440, width: 1280, height: 720)
    for size in [
      CGSize(width: 80, height: 60), CGSize(width: 4800, height: 3700),
      CGSize(width: 500, height: 15000),
    ] {
      let layout = EditorLayout(image: size, available: screen)
      XCTAssertTrue(screen.contains(layout.panel))
      XCTAssertEqual(layout.viewport.minY, layout.annotationBar.maxY)
      XCTAssertGreaterThanOrEqual(layout.actionBar.minY, layout.viewport.maxY)
      XCTAssertEqual(layout.actionBar.maxY, layout.panel.height)
      for bar in [layout.actionBar, layout.annotationBar] {
        XCTAssertEqual(bar.midX, layout.viewport.midX, accuracy: 0.5)
        XCTAssertLessThanOrEqual(bar.width, 430)
      }
      XCTAssertGreaterThanOrEqual(layout.viewport.minX, EditorLayout.shadowInset)
      XCTAssertGreaterThanOrEqual(
        layout.panel.width - layout.viewport.maxX, EditorLayout.shadowInset)
      XCTAssertEqual(layout.viewport.width, ceil(layout.zoom * size.width))
      XCTAssertLessThanOrEqual(layout.viewport.height, ceil(layout.zoom * size.height))
    }
    let region = CGRect(x: -1200, y: 15, width: 320, height: 160)
    let bar = RecordingLayout.toolbar(target: region, visible: screen)
    XCTAssertLessThan(bar.height, 150)
    XCTAssertTrue(screen.contains(bar))
    XCTAssertFalse(region.intersects(bar))
    let wide = CGRect(x: -1400, y: -100, width: 1920, height: 1080)
    let fit = RecordingLayout.overlay(selected: wide, screen: screen)
    XCTAssertTrue(screen.contains(fit))
    XCTAssertEqual(fit.width / fit.height, wide.width / wide.height, accuracy: 0.01)
  }

  @MainActor func testPinnedImageNeedsAnExplicitUnpin() async throws {
    _ = NSApplication.shared
    let view = PinnedImage(frame: CGRect(x: 0, y: 0, width: 140, height: 90))
    var edited = false
    var closed = false
    view.edit = { edited = true }
    view.close = { closed = true }
    view.layoutSubtreeIfNeeded()
    view.rightMouseDown(
      with: try XCTUnwrap(
        NSEvent.mouseEvent(
          with: .rightMouseDown,
          location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
          eventNumber: 1, clickCount: 1, pressure: 1)))
    XCTAssertFalse(closed)
    let buttons = view.subviews.compactMap { $0 as? NSButton }
    let edit = try XCTUnwrap(buttons.first { $0.toolTip == "编辑贴图" })
    let close = try XCTUnwrap(buttons.first { $0.toolTip == "取消贴图" })
    XCTAssertFalse(edited)
    for size in [
      CGSize(width: 140, height: 90), CGSize(width: 28, height: 150),
      CGSize(width: 150, height: 28), CGSize(width: 28, height: 28),
    ] {
      view.setFrameSize(size)
      view.layoutSubtreeIfNeeded()
      XCTAssertFalse(edit.frame.intersects(close.frame))
      for button in [edit, close] {
        XCTAssertTrue(button.acceptsFirstMouse(for: nil))
        XCTAssertTrue(view.bounds.contains(button.frame))
        XCTAssertTrue(view.hitTest(CGPoint(x: button.frame.midX, y: button.frame.midY)) === button)
      }
    }
    edit.performClick(nil)
    XCTAssertTrue(edited)
    XCTAssertFalse(closed)
    close.performClick(nil)
    XCTAssertTrue(closed)
  }

  @MainActor func testEditorToolsFitWithoutShowingTheEditor() async {
    _ = NSApplication.shared
    for width in [400.0, 600.0, 1280.0] {
      let layout = EditorLayout(
        image: CGSize(width: 120, height: 100),
        available: CGRect(x: 0, y: 0, width: width, height: 720))
      for tool in Tool.allCases {
        let controls = Controls()
        controls.editor = true
        controls.compact = layout.annotationBar.width < EditorLayout.toolWidth
        controls.tool = tool
        if tool != .select && tool != .mask { controls.selection = tool }
        let tools = NSHostingView(rootView: Toolbar(c: controls)).fittingSize
        XCTAssertLessThanOrEqual(tools.width, layout.annotationBar.width, tool.title)
        XCTAssertLessThanOrEqual(tools.height, layout.annotationBar.height, tool.title)
        for mode in ["edit", "pin", "scroll"] {
          controls.editingPin = mode == "pin"
          controls.scroll = mode == "scroll"
          let actions = NSHostingView(rootView: ShotActions(c: controls)).fittingSize
          XCTAssertLessThanOrEqual(actions.width, layout.actionBar.width, "\(mode) \(tool.title)")
          XCTAssertLessThanOrEqual(actions.height, layout.actionBar.height, tool.title)
        }
      }
    }
  }

  @MainActor func testRecordingBarFitsWithoutOpeningAnyWindows() async {
    _ = NSApplication.shared
    let owner = SafeShotApp()
    let model = owner.movies
    model.options.masks = [.init(rect: FilmMask.unit)]
    for width in [600.0, 740.0, 1280.0] {
      let display = CGRect(x: 0, y: 0, width: width, height: 680)
      let bar = RecordingLayout.toolbar(target: display, visible: display)
      let view = NSHostingView(
        rootView: RecordingSetup(
          model: model,
          name: "窗口 · Safe Shot 测试窗口", compact: bar.width < 730))
      let size = view.fittingSize
      print("Recording toolbar \(size) inside \(bar.size)")
      XCTAssertLessThanOrEqual(size.width, bar.width)
      XCTAssertLessThanOrEqual(size.height, bar.height)
    }
  }
}
