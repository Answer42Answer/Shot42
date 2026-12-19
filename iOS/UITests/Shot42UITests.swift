import XCTest

@MainActor final class Shot42UITests: XCTestCase {
  private func app(sample: Bool = true, english: Bool = false, mode: String = "") -> XCUIApplication
  {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-shotLanguage", english ? "en" : "zh-Hans"]
    if sample { app.launchArguments.append("--shot42-check") }
    if !mode.isEmpty { app.launchArguments.append(mode) }
    app.launch()
    return app
  }
  private func drag(
    _ app: XCUIApplication, _ x: CGFloat, _ y: CGFloat, _ dx: CGFloat, _ dy: CGFloat
  ) {
    let a = app.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y))
    let b = app.coordinate(withNormalizedOffset: CGVector(dx: x + dx, dy: y + dy))
    a.press(forDuration: 0.1, thenDragTo: b)
  }
  private func manual(_ horizontal: Bool) {
    let ui = app(mode: horizontal ? "--horizontal" : "--vertical")
    let seam = ui.buttons["seam-0"]
    XCTAssertTrue(seam.waitForExistence(timeout: 15))
    ui.buttons["seams"].tap()
    let before = ui.otherElements["edge-before"]
    let after = ui.otherElements["edge-after"]
    XCTAssertTrue(before.waitForExistence(timeout: 4))
    XCTAssertEqual(before.value as? String, "0 px")
    XCTAssertEqual(after.value as? String, "0 px")
    if horizontal { drag(ui, 0.20, 0.36, 0.17, 0) } else { drag(ui, 0.45, 0.20, 0, 0.12) }
    XCTAssertNotEqual(before.value as? String, "0 px")
    if horizontal { drag(ui, 0.82, 0.36, -0.15, 0) } else { drag(ui, 0.45, 0.63, 0, -0.13) }
    XCTAssertNotEqual(after.value as? String, "0 px")
    ui.buttons["apply-edge"].tap()
    XCTAssertTrue(ui.buttons["撤销"].isEnabled)
    ui.buttons["撤销"].tap()
    XCTAssertTrue(ui.buttons["重做"].isEnabled)
    ui.buttons["重做"].tap()
    ui.buttons["seam-0"].tap()
    XCTAssertTrue(before.waitForExistence(timeout: 4))
    XCTAssertNotEqual(before.value as? String, "0 px")
    XCTAssertNotEqual(after.value as? String, "0 px")
  }
  func testStartAtTopAndBottomActions() {
    let ui = app()
    let edit = ui.buttons["annotate"]
    XCTAssertTrue(edit.waitForExistence(timeout: 15))
    let board = ui.scrollViews["join-board"].firstMatch
    XCTAssertTrue(board.waitForExistence(timeout: 4))
    let seam = ui.buttons["seam-0"]
    XCTAssertTrue(seam.waitForExistence(timeout: 3))
    // The first join in this fixture is around row 560 of a 420px-wide image.
    XCTAssertGreaterThan(seam.frame.midY - board.frame.minY, board.frame.width * 1.15)
    capture(ui, "top")
    for left in ["annotate", "watermark"] {
      let item = ui.buttons[left]
      XCTAssertTrue(item.waitForExistence(timeout: 5))
      for id in ["export-copy", "export-share", "export-save"] {
        let output = ui.buttons[id]
        XCTAssertTrue(output.isHittable)
        XCTAssertGreaterThan(output.frame.minX, item.frame.minX)
        XCTAssertGreaterThan(output.frame.midY, ui.frame.height * 0.75)
        XCTAssertEqual(output.frame.midY, item.frame.midY, accuracy: 4)
      }
      if left == "annotate" { edit.tap() }
    }
    capture(ui, "editor")
  }

  func testDiscardAnchoredAtClose() {
    let ui = editor()
    ui.buttons["tool-rectangle"].tap()
    drag(ui, 0.2, 0.27, 0.43, 0.13)
    let close = ui.buttons["editor-close"]
    let origin = close.frame
    close.tap()
    let discard = ui.buttons["discard-edits"]
    XCTAssertTrue(discard.waitForExistence(timeout: 5))
    capture(ui, "discard")
    XCTAssertGreaterThan(ui.staticTexts["discard-title"].frame.minY, origin.maxY + 8)
    XCTAssertGreaterThan(discard.frame.midY, origin.maxY)
    XCTAssertLessThan(discard.frame.midY, origin.maxY + 180)
    XCTAssertLessThan(discard.frame.minX, origin.maxX + 20)
    ui.buttons["keep-editing"].tap()
    XCTAssertTrue(discard.waitForNonExistence(timeout: 5))
    XCTAssertTrue(ui.buttons["撤销"].isEnabled)
    close.tap()
    discard.tap()
    XCTAssertTrue(ui.buttons["settings"].waitForExistence(timeout: 6))
  }

  func testHorizontal() { manual(true) }
  func testVertical() { manual(false) }
  func testVisitAnotherJoinWithoutChangingIt() {
    let ui = app(mode: "--vertical")
    let first = ui.buttons["seam-0"]
    XCTAssertTrue(first.waitForExistence(timeout: 15))
    ui.buttons["seams"].tap()
    let before = ui.otherElements["edge-before"]
    XCTAssertTrue(before.waitForExistence(timeout: 3))
    drag(ui, 0.45, 0.25, 0, 0.12)
    let saved = before.value as? String
    XCTAssertNotNil(saved)
    XCTAssertNotEqual(saved, "0 px")
    ui.buttons["下一处"].tap()
    XCTAssertTrue(ui.staticTexts["第 2 和 3 张"].waitForExistence(timeout: 3))
    XCTAssertEqual(before.value as? String, "0 px")
    ui.buttons["上一处"].tap()
    XCTAssertTrue(ui.staticTexts["第 1 和 2 张"].waitForExistence(timeout: 3))
    XCTAssertEqual(before.value as? String, saved)
    ui.buttons["apply-edge"].tap()
    ui.buttons["annotate"].tap()
    XCTAssertTrue(ui.buttons["tool-crop"].waitForExistence(timeout: 4))
  }
  func testUncertainOnly() {
    let ui = app(mode: "--gap")
    let repair = ui.buttons["unmatched"]
    XCTAssertTrue(repair.waitForExistence(timeout: 15))
    repair.tap()
    XCTAssertTrue(ui.staticTexts["第 2 和 3 张"].waitForExistence(timeout: 4))
    drag(ui, 0.45, 0.25, 0, 0.08)
    ui.buttons["apply-edge"].tap()
    XCTAssertTrue(ui.buttons["annotate"].waitForExistence(timeout: 5))
    XCTAssertFalse(repair.exists)
  }
  private func editor() -> XCUIApplication {
    let ui = app()
    XCTAssertTrue(ui.buttons["annotate"].waitForExistence(timeout: 15))
    ui.buttons["annotate"].tap()
    XCTAssertTrue(ui.buttons["tool-rectangle"].waitForExistence(timeout: 5))
    return ui
  }
  private func capture(_ ui: XCUIApplication, _ name: String) {
    let shot = XCTAttachment(screenshot: ui.screenshot())
    shot.name = name
    shot.lifetime = .keepAlways
    add(shot)
  }
  // Measure the painted red annotation on the neutral fixture. Ignore handles,
  // the toolbar swatches and the chrome outside the canvas.
  private func ink(_ ui: XCUIApplication) throws -> CGRect {
    let image = try XCTUnwrap(ui.screenshot().image.cgImage)
    let w = image.width
    let h = image.height
    let ctx = try XCTUnwrap(
      CGContext(
        data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
    let bytes = try XCTUnwrap(ctx.data).assumingMemoryBound(to: UInt8.self)
    var area = CGRect.null
    for y in stride(from: h / 5, to: h * 65 / 100, by: 2) {
      for x in stride(from: w / 12, to: w * 11 / 12, by: 2) {
        let p = bytes + (w * y + x) * 4
        if p[0] > 200 && p[1] < 110 && p[2] < 110 {
          area = area.union(CGRect(x: x, y: y, width: 1, height: 1))
        }
      }
    }
    XCTAssertFalse(area.isNull)
    return area.applying(CGAffineTransform(scaleX: 1 / CGFloat(w), y: 1 / CGFloat(h)))
  }
  private func adjustShape(_ symbol: String) throws {
    let ui = editor()
    ui.buttons["tool-" + symbol].tap()
    drag(ui, 0.22, 0.29, 0.45, 0.17)
    let original = try ink(ui)
    drag(ui, 0.45, 0.38, 0.08, 0.05)
    let moved = try ink(ui)
    XCTAssertGreaterThan(moved.midY - original.midY, 0.025)
    XCTAssertEqual(original.width, moved.width, accuracy: 0.025)
    // Start a little off the visible grip, like a fingertip.
    drag(ui, 0.72, 0.52, 0.10, 0.08)
    let larger = try ink(ui)
    XCTAssertGreaterThan(larger.height - moved.height, 0.045)
    XCTAssertEqual(moved.minX, larger.minX, accuracy: 0.025)
    capture(ui, symbol)
    ui.buttons["撤销"].tap()
    XCTAssertEqual(try ink(ui).height, moved.height, accuracy: 0.025)
  }
  func testTouchRectangle() throws { try adjustShape("rectangle") }
  func testTouchArrow() throws { try adjustShape("arrow.up.right") }
  func testTouchTypeOnImage() throws {
    let ui = editor()
    ui.buttons["tool-t.square"].tap()
    let at = ui.coordinate(withNormalizedOffset: CGVector(dx: 0.24, dy: 0.36))
    at.tap()
    let field = ui.textFields["inline-label"]
    XCTAssertTrue(field.waitForExistence(timeout: 4))
    XCTAssertFalse(ui.alerts.firstMatch.exists)
    field.typeText("Shot42")
    capture(ui, "typing")
    ui.buttons["finish-label"].tap()
    XCTAssertTrue(field.waitForNonExistence(timeout: 4))
    let letters = try ink(ui)
    ui.coordinate(withNormalizedOffset: CGVector(dx: letters.midX, dy: letters.midY)).tap()
    XCTAssertTrue(field.waitForExistence(timeout: 4))
    XCTAssertEqual(field.value as? String, "Shot42")
    field.typeText("!")
    ui.buttons["finish-label"].tap()
    capture(ui, "label")
    XCTAssertTrue(ui.buttons["撤销"].isEnabled)
  }
  func testSeamsMaskUndoAndCrop() {
    let ui = app()
    let annotate = ui.buttons["annotate"]
    XCTAssertTrue(annotate.waitForExistence(timeout: 15))
    annotate.tap()
    let mask = ui.buttons["tool-square.grid.3x3.fill"]
    XCTAssertTrue(mask.waitForExistence(timeout: 4))
    mask.tap()
    XCTAssertTrue(ui.buttons["纯色"].waitForExistence(timeout: 2))
    ui.buttons["纯色"].tap()
    XCTAssertTrue(ui.sliders["mask-size"].exists)
    drag(ui, 0.21, 0.3, 0.56, 0.16)
    capture(ui, "stroke")
    XCTAssertTrue(ui.buttons["撤销"].isEnabled)
    ui.buttons["撤销"].tap()
    let crop = ui.buttons["tool-crop"]
    if !crop.isHittable { mask.swipeLeft() }
    crop.tap()
    drag(ui, 0.21, 0.3, 0.56, 0.10)
    XCTAssertTrue(ui.staticTexts["仅导出亮区"].waitForExistence(timeout: 3))
    ui.buttons["还原"].tap()
  }
  func testWatermarkEnglish() {
    let ui = app(english: true)
    XCTAssertTrue(ui.buttons["annotate"].waitForExistence(timeout: 15))
    ui.buttons["annotate"].tap()
    let stamp = ui.buttons["watermark"]
    XCTAssertTrue(stamp.waitForExistence(timeout: 5))
    stamp.tap()
    let toggle = ui.switches["Watermark"].firstMatch
    XCTAssertTrue(toggle.waitForExistence(timeout: 3))
    if toggle.value as? String != "1" {
      toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
    }
    XCTAssertTrue(ui.buttons["Tile"].firstMatch.waitForExistence(timeout: 4))
    for name in ["Single", "Tile", "Vertical", "Diagonal"] {
      let choice = ui.buttons[name].firstMatch
      choice.tap()
      XCTAssertTrue(choice.isSelected)
    }
    capture(ui, "pattern")
    ui.buttons["Apply"].tap()
    XCTAssertTrue(ui.buttons["Apply"].waitForNonExistence(timeout: 4))
    capture(ui, "applied")
    XCTAssertTrue(ui.buttons["export-save"].waitForExistence(timeout: 3))
  }
  #if targetEnvironment(simulator)
    // Exercise the real album with simulator sample photos, not the editor fixture.
    private func album(english: Bool = false) -> XCUIApplication {
      let ui = app(sample: false, english: english)
      let first = ui.descendants(matching: .any)["photo-0"].firstMatch
      if !first.waitForExistence(timeout: 2) {
        let spring = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let allow = spring.buttons.matching(
          NSPredicate(
            format:
              "label CONTAINS[c] 'Full Access' OR label CONTAINS '完全访问' OR label CONTAINS '全部照片'")
        ).firstMatch
        if allow.waitForExistence(timeout: 4) { allow.tap() }
      }
      XCTAssertTrue(first.waitForExistence(timeout: 6))
      XCTAssertFalse(ui.buttons["choose-picker"].exists)
      XCTAssertFalse(ui.buttons["album-next"].exists)
      XCTAssertFalse(ui.buttons["edit-single"].exists)
      XCTAssertFalse(ui.buttons["join-scroll"].exists)
      return ui
    }

    private func select(_ i: Int, in ui: XCUIApplication) {
      let photo = ui.descendants(matching: .any)["photo-\(i)"].firstMatch
      XCTAssertTrue(photo.waitForExistence(timeout: 5), "Use a simulator with sample photos")
      photo.tap()
    }

    func testCleanUpOnlyGeneratedOriginals() throws {
      guard
        ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"]?.hasPrefix(
          "Shot42-Cleanup-QA-") == true
      else { throw XCTSkip("Run on a disposable Shot42-Cleanup-QA- simulator only") }
      let spring = XCUIApplication(bundleIdentifier: "com.apple.springboard")
      let cancel = spring.buttons.matching(
        NSPredicate(format: "label IN %@", ["取消", "不允许", "Cancel", "Don’t Allow", "Don't Allow"])
      ).firstMatch
      // A previous interrupted run may have left the system sheet over SpringBoard.
      if cancel.exists {
        cancel.tap()
        XCTAssertTrue(cancel.waitForNonExistence(timeout: 6))
      }
      let ui = app(mode: "--cleanup-fixture")
      let allow = spring.buttons.matching(
        NSPredicate(
          format:
            "label CONTAINS[c] 'Full Access' OR label CONTAINS '完全访问' OR label CONTAINS '全部照片'")
      ).firstMatch
      let save = ui.buttons["export-save"]
      if !save.waitForExistence(timeout: 3), allow.waitForExistence(timeout: 60) { allow.tap() }
      let keep = ui.buttons["保留原图"]
      let remove = ui.buttons["删除 2 张原图"]
      func saved() {
        XCTAssertTrue(save.waitForExistence(timeout: 16))
        save.tap()
        XCTAssertTrue(keep.waitForExistence(timeout: 10))
        XCTAssertTrue(remove.exists)
      }
      saved()
      capture(ui, "cleanup")
      keep.tap()
      XCTAssertTrue(keep.waitForNonExistence(timeout: 5))
      saved()
      remove.tap()
      func tapPhotoConfirmation(_ button: XCUIElement) {
        XCTAssertTrue(button.waitForExistence(timeout: 15))
        // PhotoKit exposes buttons before the system sheet has finished
        // loading its thumbnails and accepting touches.
        Thread.sleep(forTimeInterval: 1.5)
        XCTAssertTrue(button.isHittable)
        button.tap()
      }
      tapPhotoConfirmation(cancel)
      XCTAssertTrue(cancel.waitForNonExistence(timeout: 5))
      if ui.buttons["好"].waitForExistence(timeout: 2) { ui.buttons["好"].tap() }
      saved()
      remove.tap()
      let confirm = spring.buttons.matching(
        NSPredicate(
          format: "label IN %@", ["删除", "允许", "Delete", "Allow", "删除照片", "Delete Photos"])
      ).firstMatch
      tapPhotoConfirmation(confirm)
      XCTAssertTrue(ui.buttons["好"].waitForExistence(timeout: 10))
      ui.buttons["好"].tap()
      ui.buttons["editor-close"].tap()
      XCTAssertTrue(ui.staticTexts["cleanup-pass"].waitForExistence(timeout: 8))
    }

    func testAlbumPermissionFallback() {
      let target = XCUIApplication()
      target.resetAuthorizationStatus(for: .photos)
      defer { target.resetAuthorizationStatus(for: .photos) }
      let ui = app(sample: false)
      let spring = XCUIApplication(bundleIdentifier: "com.apple.springboard")
      let deny = spring.buttons.matching(
        NSPredicate(format: "label IN %@", ["不允许", "拒绝", "Don’t Allow", "Don't Allow"])
      ).firstMatch
      XCTAssertTrue(deny.waitForExistence(timeout: 8))
      deny.tap()
      if ui.images["PickerOnboardingViewIcon"].waitForExistence(timeout: 3) {
        ui.buttons.matching(NSPredicate(format: "label IN %@", ["好", "OK"])).firstMatch.tap()
      }
      XCTAssertFalse(ui.buttons["choose-picker"].exists)
      for i in 0...1 {
        let photo = ui.images.matching(identifier: "PXGGridLayout-Info").element(boundBy: i)
        XCTAssertTrue(photo.waitForExistence(timeout: 5))
        let frame = photo.frame
        ui.coordinate(withNormalizedOffset: .zero)
          .withOffset(CGVector(dx: frame.midX, dy: frame.midY)).tap()
      }
      XCTAssertTrue(ui.buttons["join-scroll"].waitForExistence(timeout: 4))
      ui.buttons["join-scroll"].tap()
      XCTAssertTrue(ui.buttons["annotate"].waitForExistence(timeout: 15))
    }

    func testSwipeSelection() {
      let ui = album()
      let cells = ui.descendants(matching: .any)
      XCTAssertTrue(cells["photo-2"].firstMatch.waitForExistence(timeout: 5))
      func point(_ i: Int) -> XCUICoordinate {
        let f = cells["photo-\(i)"].firstMatch.frame
        return ui.coordinate(withNormalizedOffset: .zero).withOffset(
          CGVector(dx: f.midX, dy: f.midY))
      }
      point(0).tap()
      XCTAssertTrue(ui.buttons["edit-single"].waitForExistence(timeout: 4))
      point(1).press(forDuration: 0.08, thenDragTo: point(2))
      XCTAssertTrue(ui.staticTexts["已选 3 张"].waitForExistence(timeout: 4))
      point(2).press(forDuration: 0.08, thenDragTo: point(1))
      XCTAssertTrue(ui.staticTexts["已选 1 张"].waitForExistence(timeout: 4))
      point(0).tap()
      XCTAssertTrue(ui.staticTexts["Shot42"].waitForExistence(timeout: 4))
      point(0).press(forDuration: 0.08, thenDragTo: point(5))
      XCTAssertTrue(ui.staticTexts["已选 6 张"].waitForExistence(timeout: 4))
      for i in 0..<6 {
        XCTAssertTrue(cells["thumbnail-\(i)"].firstMatch.waitForExistence(timeout: 4))
      }
      capture(ui, "swipe")
      ui.buttons["join-vertical"].tap()
      XCTAssertTrue(ui.buttons["seam-0"].waitForExistence(timeout: 15))
    }
    func testAlbumSelection() {
      let ui = album()
      select(0, in: ui)
      XCTAssertTrue(ui.staticTexts["已选 1 张"].waitForExistence(timeout: 4))
      XCTAssertTrue(ui.buttons["edit-single"].isHittable)
      XCTAssertFalse(ui.buttons["join-scroll"].exists)
      select(1, in: ui)
      XCTAssertTrue(ui.staticTexts["已选 2 张"].waitForExistence(timeout: 4))
      XCTAssertFalse(ui.buttons["edit-single"].exists)
      XCTAssertFalse(ui.buttons["album-next"].exists)
      for (mode, label) in [("scroll", "自动长截图"), ("vertical", "纵向拼接"), ("horizontal", "横向拼接")] {
        let action = ui.buttons["join-" + mode]
        XCTAssertEqual(action.label, label)
        XCTAssertTrue(action.isHittable)
        XCTAssertGreaterThanOrEqual(action.frame.height, 44)
      }
      let selected = XCTAttachment(screenshot: ui.screenshot())
      selected.lifetime = .keepAlways
      add(selected)
      ui.buttons["join-scroll"].tap()
      XCTAssertTrue(ui.buttons["annotate"].waitForExistence(timeout: 15))
      XCTAssertTrue(ui.buttons["unmatched"].exists)
    }
    func testAlbumClearThenEditSinglePhoto() {
      let ui = album(english: true)
      select(0, in: ui)
      select(1, in: ui)
      XCTAssertTrue(ui.buttons["join-horizontal"].waitForExistence(timeout: 4))
      XCTAssertEqual(ui.buttons["join-scroll"].label, "Auto stitch")
      select(1, in: ui)
      XCTAssertTrue(ui.buttons["edit-single"].waitForExistence(timeout: 4))
      XCTAssertFalse(ui.buttons["join-vertical"].exists)
      XCTAssertTrue(ui.buttons["album-clear"].waitForExistence(timeout: 4))
      ui.buttons["album-clear"].tap()
      XCTAssertTrue(ui.staticTexts["Shot42"].waitForExistence(timeout: 4))
      XCTAssertFalse(ui.buttons["edit-single"].exists)
      select(0, in: ui)
      XCTAssertTrue(ui.staticTexts["1 selected"].waitForExistence(timeout: 4))
      ui.buttons["edit-single"].tap()
      XCTAssertTrue(ui.buttons["tool-crop"].waitForExistence(timeout: 15))
    }
    private func openManualJoin(_ mode: String) {
      let ui = album()
      select(0, in: ui)
      select(1, in: ui)
      let action = ui.buttons["join-" + mode]
      XCTAssertTrue(action.waitForExistence(timeout: 4))
      action.tap()
      XCTAssertTrue(ui.buttons["seam-0"].waitForExistence(timeout: 15))
      ui.buttons["seams"].tap()
      XCTAssertTrue(ui.staticTexts["第 1 和 2 张"].waitForExistence(timeout: 4))
      let hint = mode == "horizontal" ? "左右推图，对齐接缝" : "上下推图，对齐接缝"
      XCTAssertTrue(ui.staticTexts[hint].exists)
    }
    func testAlbumVertical() { openManualJoin("vertical") }
    func testAlbumHorizontal() { openManualJoin("horizontal") }
    func testSettings() {
      let ui = album()
      let settings = ui.buttons["settings"]
      XCTAssertTrue(settings.waitForExistence(timeout: 10))
      settings.tap()
      XCTAssertTrue(ui.staticTexts["设置"].waitForExistence(timeout: 3))
      ui.buttons["settings-done"].tap()
      XCTAssertFalse(ui.buttons["scroll-capture"].exists)
    }
  #endif
}
