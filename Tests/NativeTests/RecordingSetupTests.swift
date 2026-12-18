#if DEBUG
  import AppKit
  import Carbon.HIToolbox
  import ScreenCaptureKit
  import SwiftUI
  import XCTest

  @testable import SafeShot

  @MainActor final class RecordingSetupTests: XCTestCase {
    @MainActor private final class Fixture {
      let app = SafeShotApp()
      let model: MovieController
      let panel: ShotPanel
      let canvas: CanvasView
      let screen: NSScreen
      var bar: ShotPanel!
      let suite = "SafeShot.recordingSetupTests." + UUID().uuidString
      let initial = CGRect(x: 60, y: 70, width: 260, height: 190)
      init() throws {
        _ = NSApplication.shared
        screen = try XCTUnwrap(NSScreen.main)
        let preferences = try XCTUnwrap(UserDefaults(suiteName: suite))
        preferences.set(10, forKey: "filmDelay")
        preferences.set(false, forKey: "filmMic")
        preferences.set(false, forKey: "filmSound")
        model = MovieController(
          owner: app, shade: RecordingShade(present: { XCTAssertFalse($0.isVisible) }),
          defaults: preferences)
        canvas = try CanvasView(Raster(1600, 1080).image(), scale: 2)
        panel = ShotPanel(CGRect(origin: screen.frame.origin, size: canvas.bounds.size))
        panel.contentView = canvas
        canvas.crop = initial
        app.presentShot = { [weak self] panel, mode in
          XCTAssertFalse(panel.isVisible)
          if mode == .editor { self?.bar = panel }
        }
        // No display enumeration, system recording request or real screen content.
        model.prepareRegion(
          initial, on: screen, filter: SCContentFilter(), canvas: canvas, panel: panel)
        model.maskSource = { target in try Raster(target.width, target.height).image() }
      }
      func finish() {
        model.endReview()
        UserDefaults.standard.removePersistentDomain(forName: suite)
      }
      func pointer(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat) throws {
        let event = try XCTUnwrap(
          NSEvent.mouseEvent(
            with: type, location: canvas.convert(CGPoint(x: x, y: y), to: nil), modifierFlags: [],
            timestamp: 0, windowNumber: panel.windowNumber, context: nil, eventNumber: 1,
            clickCount: 1, pressure: 1))
        switch type {
        case .leftMouseDown: canvas.mouseDown(with: event)
        case .leftMouseDragged: canvas.mouseDragged(with: event)
        default: canvas.mouseUp(with: event)
        }
      }
      func key(
        _ code: UInt16, _ text: String, toolbar: Bool = false,
        flags: NSEvent.ModifierFlags = []
      ) throws {
        let recipient: ShotPanel = toolbar ? bar : panel
        let e = try XCTUnwrap(
          NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
            windowNumber: recipient.windowNumber, context: nil, characters: text,
            charactersIgnoringModifiers: text, isARepeat: false, keyCode: code))
        recipient.sendEvent(e)
      }
    }

    func testMoveResizeRedrawNudgeAndCancelCountdown() async throws {
      let f = try Fixture()
      defer { f.finish() }
      let model = f.model
      XCTAssertTrue(model.canStart)
      XCTAssertTrue(model.canAdjust)
      let host = try XCTUnwrap(f.bar.contentView as? RecordingHost<RecordingSetup>)
      XCTAssertTrue(host.acceptsFirstMouse(for: nil))
      let first = f.bar.frame
      try f.pointer(.leftMouseDown, 180, 145)
      try f.pointer(.leftMouseDragged, 290, 220)
      XCTAssertFalse(model.canStart)
      try f.key(36, "\r")
      XCTAssertEqual(model.phase, .setup)
      try f.pointer(.leftMouseUp, 300, 225)
      XCTAssertTrue(model.canStart)
      XCTAssertNotEqual(first, f.bar.frame)
      XCTAssertEqual(model.target?.area, CGRect(x: 180, y: 150, width: 260, height: 190))
      try f.pointer(.leftMouseDown, 440, 340)
      try f.pointer(.leftMouseUp, 620, 410)
      XCTAssertEqual(model.target?.pixels, CGSize(width: 880, height: 520))
      XCTAssertEqual(model.target?.configuration(model.options).sourceRect, f.canvas.crop)
      try f.pointer(.leftMouseDown, 180, 240)
      try f.pointer(.leftMouseUp, 615, 240)
      XCTAssertEqual(f.canvas.crop, model.target?.area)
      try f.pointer(.leftMouseDown, 104, 95)
      try f.pointer(.leftMouseUp, 488, 289)
      try f.key(124, "", toolbar: true)
      try f.key(125, "", flags: .shift)
      let final = CGRect(x: 104.5, y: 100, width: 384, height: 194)
      XCTAssertEqual(model.target?.area, final)
      XCTAssertEqual(f.canvas.crop, final)
      let normal = f.bar.frame
      try f.key(48, "\t")
      XCTAssertNotEqual(f.bar.frame, normal)
      try f.key(48, "\t", toolbar: true)
      XCTAssertEqual(f.bar.frame, normal)
      var reserved = [ScrollKey: EventHotKeyID]()
      f.app.keys.scrollKeys.register = { key, id in
        reserved[key] = id
        return { reserved[key] = nil }
      }
      // Return starts the real countdown with private preferences. Cancel before capture.
      try f.key(36, "\r", toolbar: true)
      XCTAssertEqual(model.phase, .authorizing)
      for _ in 0..<50 where model.phase == .authorizing {
        try await Task.sleep(for: .milliseconds(5))
      }
      XCTAssertEqual(model.phase, .countdown)
      XCTAssertFalse(model.canStart)
      XCTAssertEqual(Set(reserved.keys), [.escape])
      let escape = try XCTUnwrap(reserved[.escape])
      XCTAssertTrue(f.app.keys.scrollKeys.handle(escape))
      XCTAssertTrue(reserved.isEmpty)
      XCTAssertFalse(f.app.keys.scrollKeys.handle(escape))
      XCTAssertTrue(model.canStart)
      XCTAssertFalse(f.panel.ignoresMouseEvents)
      XCTAssertEqual(model.target?.area, final)
      try f.pointer(.leftMouseDown, 190, 170)
      try f.pointer(.leftMouseUp, 195, 170)
      XCTAssertEqual(model.target?.area, final.offsetBy(dx: 5, dy: 0))
      try f.key(76, "\r")
      XCTAssertEqual(model.phase, .authorizing)
      model.endReview()
      XCTAssertFalse(model.engaged)
    }

    func testMaskUsesAdjustedAreaAndUndoRestoresHandles() async throws {
      let f = try Fixture()
      defer { f.finish() }
      let model = f.model
      try f.pointer(.leftMouseDown, 320, 260)
      try f.pointer(.leftMouseUp, 440, 280)
      model.chooseShield(.follow)
      XCTAssertFalse(model.canStart)
      for _ in 0..<50 where model.loadingMask { try await Task.sleep(for: .milliseconds(5)) }
      XCTAssertEqual(model.poster?.width, 760)
      XCTAssertEqual(model.poster?.height, 420)
      XCTAssertFalse(model.canStart)
      XCTAssertFalse(model.canAdjust)
      model.options.masks.append(FilmMask(rect: FilmMask.unit, follows: true))
      XCTAssertTrue(model.canStart)
      model.drawingMask = true
      XCTAssertFalse(model.canStart)
      model.drawingMask = false
      try f.key(53, "\u{1b}", toolbar: true)
      XCTAssertEqual(model.tool, .watch)
      XCTAssertFalse(model.canAdjust)
      try f.key(6, "z", toolbar: true, flags: .command)
      XCTAssertTrue(model.canAdjust)
      XCTAssertTrue(model.canStart)
      XCTAssertNil(model.poster)
      model.chooseShield(.fixed)
      model.chooseShield(.watch)
      await Task.yield()
      XCTAssertNil(model.poster)
      XCTAssertTrue(model.canAdjust)
      try f.key(53, "\u{1b}")
      XCTAssertFalse(model.engaged)
    }

    func testFailedMaskCannotSilentlyStartUnguarded() async throws {
      let f = try Fixture()
      defer { f.finish() }
      f.model.maskSource = { _ in throw ShotError.lost }
      f.model.chooseShield(.fixed)
      for _ in 0..<50 where f.model.loadingMask { try await Task.sleep(for: .milliseconds(5)) }
      XCTAssertFalse(f.model.message.isEmpty)
      XCTAssertFalse(f.model.canStart)
      try f.key(36, "\r", toolbar: true)
      XCTAssertEqual(f.model.phase, .setup)
      try f.key(53, "\u{1b}", toolbar: true)
      XCTAssertTrue(f.model.canStart)
      XCTAssertTrue(f.model.canAdjust)
    }

    func testStartControlInRealSetupBar() async throws {
      let f = try Fixture()
      defer { f.finish() }
      let host = try XCTUnwrap(f.bar.contentView)
      host.layoutSubtreeIfNeeded()
      func findStart(_ view: NSView) -> StartRecordingButton.Control? {
        if let button = view as? StartRecordingButton.Control { return button }
        for child in view.subviews {
          if let button = findStart(child) { return button }
        }
        return nil
      }
      let start = try XCTUnwrap(findStart(host))
      XCTAssertTrue(start.isEnabled)
      XCTAssertTrue(start.acceptsFirstMouse(for: nil))
      XCTAssertTrue(host.bounds.contains(start.convert(start.bounds, to: host)))
      XCTAssertEqual(start.title, "开始录制")
      f.model.drawingMask = true
      host.layoutSubtreeIfNeeded()
      XCTAssertFalse(start.isEnabled)
      start.performClick(nil)
      XCTAssertEqual(f.model.phase, .setup)
      f.model.drawingMask = false
      host.layoutSubtreeIfNeeded()
      XCTAssertTrue(start.isEnabled)
      start.performClick(nil)
      XCTAssertEqual(f.model.phase, .authorizing)
      for _ in 0..<50 where f.model.phase == .authorizing {
        try await Task.sleep(for: .milliseconds(5))
      }
      XCTAssertEqual(f.model.phase, .countdown)
      f.model.stopOrShow()
      XCTAssertTrue(f.model.canStart)
      XCTAssertEqual(f.model.phase, .setup)
      XCTAssertFalse(f.bar.isVisible)
    }

    func testRecordButtonStaysRedEvenInInactivePanel() async throws {
      _ = NSApplication.shared
      for dark in [false, true] {
        for ready in [false, true] {
          let button = StartRecordingButton(waiting: false) {}.disabled(!ready)
            .environment(\.colorScheme, dark ? .dark : .light)
            .environment(\.controlActiveState, .inactive)
          let host = NSHostingView(rootView: button)
          let panel = ShotPanel(CGRect(origin: .zero, size: host.fittingSize))
          panel.contentView = host
          host.layoutSubtreeIfNeeded()
          let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
          host.cacheDisplay(in: host.bounds, to: bitmap)
          let image = try Raster(XCTUnwrap(bitmap.cgImage))
          let red = (0..<(image.w * image.h)).filter { index in
            let p = 4 * index
            return image.bytes[p] > 165 && image.bytes[p + 1] < 100 && image.bytes[p + 2] < 120
          }
          XCTAssertEqual(red.count > image.w * image.h / 3, ready)
          XCTAssertFalse(panel.isVisible)
        }
      }
    }
  }
#endif
