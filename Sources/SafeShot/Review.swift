#if DEBUG
  import AppKit
  import AVFoundation

  // Only the debug review bundle invokes this walkthrough. No desktop capture,
  // global event injection, TCC requests or general pasteboard writes.
  @MainActor extension SafeShotApp {
    func review() async {
      guard Bundle.main.bundleIdentifier == "studio.safeshot.review",
        let path = ProcessInfo.processInfo.environment["SHOT_REVIEW"]
      else { return }
      let board = NSPasteboard.withUniqueName()
      reviewClipboard = board
      defer { board.releaseGlobally() }
      UserDefaults.standard.set(true, forKey: "preview")
      let dir = URL(fileURLWithPath: path, isDirectory: true)
      let log = dir.appendingPathComponent("review.log")
      func line(_ message: String) {
        let previous = (try? String(contentsOf: log, encoding: .utf8)) ?? ""
        try? (previous + message + "\n").write(to: log, atomically: true, encoding: .utf8)
      }
      func snap(_ window: NSWindow, _ name: String) async {
        try? await Task.sleep(for: .milliseconds(480))
        let signal = dir.appendingPathComponent("request")
        try? "\(window.windowNumber) \(name)\n".write(to: signal, atomically: true, encoding: .utf8)
        for _ in 0..<80 {
          if !FileManager.default.fileExists(atPath: signal.path) { break }
          try? await Task.sleep(for: .milliseconds(50))
        }
        line("\(name) \(window.frame)")
      }
      defer {
        closeCapture()
        NSApp.terminate(nil)
      }
      do {
        ShotTheme.light.select()
        UserDefaults.standard.set(ShotMaterial.glass.rawValue, forKey: ShotMaterial.key)
        NSApp.activate(ignoringOtherApps: true)
        showSettings()
        guard let settings else { throw ShotError.render }
        if CommandLine.arguments.contains("--studio-only") {
          settings.orderOut(nil)
          try await reviewMovies(Self.fixture(), snap: snap)
          line("DONE")
          return
        }
        guard settings.screen == currentScreen else { throw FilmError("设置窗口打开到其他屏幕") }
        for visible in [false, true] {
          guard setDockVisible(visible) else { throw FilmError("切换 Dock 失败") }
          try await Task.sleep(for: .milliseconds(400))
          guard NSApp.activationPolicy() == (visible ? .regular : .accessory),
            settings.isVisible, item.isVisible, item.menu != nil
          else { throw FilmError("切换 Dock 后丢失设置或菜单入口") }
        }
        line("Dock off and on, settings and menu still available")
        if let other = NSScreen.screens.first(where: { $0 != currentScreen }) {
          settings.setFrameOrigin(
            CGPoint(
              x: other.visibleFrame.midX - settings.frame.width / 2,
              y: other.visibleFrame.midY - settings.frame.height / 2))
          guard settings.screen == other else { throw FilmError("无法将设置移到外接屏") }
        }
        settings.orderOut(nil)
        _ = applicationShouldHandleReopen(NSApp, hasVisibleWindows: false)
        guard settings.screen == currentScreen else { throw FilmError("设置未回到指针所在屏幕") }
        line("Settings follow pointer on reopen")
        guard settings.isVisible else { throw FilmError("重新打开未显示设置") }
        line("Reopen brings settings to front")
        await snap(settings, "general")
        UserDefaults.standard.set(ShotMaterial.frost.rawValue, forKey: ShotMaterial.key)
        await snap(settings, "general-frost")
        UserDefaults.standard.set(ShotMaterial.solid.rawValue, forKey: ShotMaterial.key)
        await snap(settings, "general-solid")
        UserDefaults.standard.set(ShotMaterial.glass.rawValue, forKey: ShotMaterial.key)
        ShotTheme.dark.select()
        await snap(settings, "general-dark")
        guard ShotTheme.current() == .dark,
          settings.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        else { throw ShotError.render }
        ShotTheme.system.select()
        guard NSApp.appearance == nil else { throw ShotError.render }
        await snap(settings, "general-system")
        ShotTheme.light.select()
        NotificationCenter.default.post(name: .init("ReviewTab"), object: 3)
        await snap(settings, "privacy")
        ShotTheme.dark.select()
        await snap(settings, "privacy-dark")
        NotificationCenter.default.post(name: .init("ReviewTab"), object: 4)
        await snap(settings, "shortcuts")
        ShotTheme.light.select()
        for (page, name) in [
          (1, "capture"), (8, "recording"), (2, "annotations"), (5, "preview-settings"),
          (6, "export"), (7, "about"),
        ] {
          NotificationCenter.default.post(name: .init("ReviewTab"), object: page)
          await snap(settings, name)
        }
        ShotTheme.dark.select()
        settings.orderOut(nil)
        let sample = try Self.fixture()
        edit(sample)
        guard let editor,
          let scroll = editor.contentView?.subviews.compactMap({ $0 as? NSScrollView }).first,
          let canvas = scroll.documentView as? CanvasView
        else { throw ShotError.render }
        editor.orderOut(nil)
        _ = applicationShouldHandleReopen(NSApp, hasVisibleWindows: false)
        guard editor.isVisible, !settings.isVisible else { throw FilmError("未回到原截图编辑器") }
        line("Reopen preserves current editor")
        func key(
          _ target: CanvasView, _ code: UInt16, _ text: String, _ mods: NSEvent.ModifierFlags = []
        ) {
          guard let w = target.window else { return }
          let e = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: mods,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber,
            context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false,
            keyCode: code)!
          if !mods.contains(.command) || !w.performKeyEquivalent(with: e) { w.sendEvent(e) }
        }
        func drag(_ target: CanvasView, _ x: CGFloat, _ y: CGFloat, _ x2: CGFloat, _ y2: CGFloat) {
          guard let w = target.window else { return }
          for type in [NSEvent.EventType.leftMouseDown, .leftMouseDragged, .leftMouseUp] {
            let point = type == .leftMouseDown ? CGPoint(x: x, y: y) : CGPoint(x: x2, y: y2)
            let e = NSEvent.mouseEvent(
              with: type, location: target.convert(point, to: nil), modifierFlags: [],
              timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber,
              context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
            w.sendEvent(e)
          }
        }
        try? await Task.sleep(for: .milliseconds(350))
        key(canvas, 46, "m")
        drag(canvas, 60, 196, 235, 229)
        guard canvas.marks.first?.tool == .mask else {
          line("FAIL mask \(canvas.marks.count)")
          await snap(editor, "error")
          return
        }
        let first = try canvas.result()
        let originalPad = canvas.marks[0].mask.pad
        UserDefaults.standard.set(0, forKey: "pad")
        canvas.updateMask()
        guard canvas.marks[0].mask.pad >= originalPad else { throw ShotError.render }
        UserDefaults.standard.set(4, forKey: "pad")
        key(canvas, 15, "r")
        drag(canvas, 516, 188, 688, 234)
        key(canvas, 0, "a")
        drag(canvas, 461, 286, 540, 242)
        key(canvas, 9, "v")
        drag(canvas, 461, 286, 468, 286)
        line("after move \(canvas.marks.count) \(String(describing:canvas.marks.last?.points))")
        key(canvas, 51, "\u{7f}")
        guard canvas.marks.count == 2 else { throw ShotError.render }
        line("after delete \(canvas.marks.count)")
        key(canvas, 6, "z", .command)
        guard canvas.marks.count == 3 else { throw ShotError.render }
        line("after undo \(canvas.marks.count)")
        key(canvas, 6, "z", [.command, .shift])
        guard canvas.marks.count == 2 else { throw ShotError.render }
        line("after redo \(canvas.marks.count)")
        key(canvas, 6, "z", .command)
        key(canvas, 46, "m")
        await snap(editor, "editor-dark")
        let darkPNG = try canvas.result().png
        UserDefaults.standard.set(ShotMaterial.frost.rawValue, forKey: ShotMaterial.key)
        await snap(editor, "editor-frost")
        UserDefaults.standard.set(ShotMaterial.solid.rawValue, forKey: ShotMaterial.key)
        await snap(editor, "editor-solid")
        ShotTheme.light.select()
        UserDefaults.standard.set(ShotMaterial.glass.rawValue, forKey: ShotMaterial.key)
        await snap(editor, "editor-light")
        guard try canvas.result().png == darkPNG else { throw ShotError.render }
        line("Dark to light and glass to opaque: identical PNG")
        ShotTheme.light.select()
        key(canvas, 15, "r")
        await snap(editor, "editor")
        key(canvas, 17, "t")
        drag(canvas, 344, 263, 344, 263)
        line(
          "Text tool = \(canvas.controls.tool), key = \(editor.isKeyWindow), active = \(NSApp.isActive)"
        )
        line(
          "Subviews \(canvas.subviews.map{String(describing:type(of:$0))}) focus \(String(describing: editor.firstResponder))"
        )
        guard let text = canvas.subviews.compactMap({ $0 as? NSTextField }).first else {
          throw ShotError.render
        }
        line("Field editor attached = \(text.currentEditor() != nil)")
        text.stringValue = "示例航班"
        text.currentEditor()?.string = "示例航班"
        await snap(editor, "inline")
        canvas.finishText()
        guard canvas.marks.last?.text == "示例航班" else { throw ShotError.render }
        for (keyCode, letter) in [(45, "n"), (31, "o"), (37, "l"), (35, "p"), (4, "h")] {
          key(canvas, UInt16(keyCode), letter)
          drag(canvas, 318, 98, 428, 159)
          line("Tool \(letter) got \(canvas.marks.last?.tool.key ?? "-")")
          guard canvas.marks.last?.tool.key == letter else { throw ShotError.render }
          key(canvas, 6, "z", .command)
        }
        line("Tool shortcuts and inline text OK")
        key(canvas, 6, "z", .command)
        let safe = try canvas.result()
        // Exercise the real keyboard route, preview actions, and fresh session.
        guard reviewClipboard === board else { throw ShotError.paste }
        key(canvas, 8, "c", .command)
        guard self.editor == nil, board.data(forType: .png) == safe.png,
          let previewPanel = quick,
          let card = previewPanel.contentView as? NSHostingView<QuickView>
        else { throw ShotError.paste }
        countdown(true)
        guard dismiss?.isValid != true else { throw ShotError.render }
        await snap(previewPanel, "preview")
        countdown(false)
        guard dismiss?.isValid == true else { throw ShotError.render }
        board.clearContents()
        card.rootView.perform("copy")
        guard board.data(forType: .png) == safe.png,
          let next = quick?.contentView as? NSHostingView<QuickView>
        else { throw ShotError.paste }
        next.rootView.perform("edit")
        guard let reopened = self.editor,
          let scroller = reopened.contentView?.subviews.compactMap({ $0 as? NSScrollView }).first,
          let copy = scroller.documentView as? CanvasView,
          copy.marks.isEmpty, !copy.controls.undo, !copy.controls.redo
        else { throw ShotError.render }
        key(copy, 6, "z", .command)
        key(copy, 6, "z", [.shift, .command])
        guard try copy.result().png == safe.png else { throw ShotError.render }
        await snap(reopened, "flattened")
        line(
          "Isolated Cmd-C, quick copy and re-edit: identical PNG after undo and redo, empty history"
        )
        closeCapture()
        pin(first)
        if let pin = pins.values.first {
          await snap(pin, "pin")
          (pin.contentView as? PinnedImage)?.close?()
        }
        let panel = ShotPanel(CGRect(x: 0, y: 0, width: 950, height: 525))
        panel.center()
        let c = CanvasView(sample, scale: 1.6)
        panel.contentView = c
        panel.setContentSize(c.frame.size)
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(c)
        let hover = NSEvent.mouseEvent(
          with: .mouseMoved, location: CGPoint(x: 245, y: 320), modifierFlags: [],
          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
          context: nil, eventNumber: 1, clickCount: 0, pressure: 0)!
        c.mouseMoved(with: hover)
        await snap(panel, "loupe")
        c.windowTargets = [
          .init(
            id: 42, rect: CGRect(x: 40, y: 28, width: 745, height: 410),
            name: "Safe Shot")
        ]
        c.pickWindow = { _ in line("FAIL drag captured window") }
        c.mouseMoved(with: hover)
        guard c.hoverTarget?.id == 42 else { throw FilmError("悬停未选中窗口") }
        await snap(panel, "hover-window")
        drag(c, 46, 36, 900, 322)
        await snap(panel, "selection")
        key(c, 46, "m")
        drag(c, 72, 242, 294, 286)
        _ = try c.result()
        await snap(panel, "selection-mask")
        let original = try c.result().png
        key(c, 6, "z", .command)
        guard c.marks.isEmpty else { throw ShotError.render }
        key(c, 6, "z", [.shift, .command])
        guard try c.result().png == original else { throw ShotError.render }
        key(c, 48, "\t")
        await snap(panel, "moved-bar")
        panel.orderOut(nil)
        let status = ProgressModel()
        status.ready = true
        status.label = "每次向下滚动约三分之一屏"
        status.summary = "3 段   ·   2,360 px"
        status.thumbnail = try Stitcher(first.image).thumbnail()
        let bar = ShotPanel(CGRect(x: 0, y: 0, width: 476, height: 86))
        bar.center()
        bar.contentView = NSHostingView(
          rootView: ScrollBarView(status: status, finish: {}, cancel: {}))
        bar.orderFrontRegardless()
        await snap(bar, "scroll")
        bar.orderOut(nil)
        try await reviewMovies(sample, snap: snap)
        if CommandLine.arguments.contains("--web") {
          try await WebReview.run(publicSite: false, log: line)
          do { try await WebReview.run(publicSite: true, log: line) } catch {
            line("WEB public error: \(error)")
          }
        }
        line("DONE")
      } catch { line("FAIL \(error)") }
    }
    private func reviewMovies(_ image: CGImage, snap: (NSWindow, String) async -> Void) async throws
    {
      defer { movies.endReview() }
      guard let setup = movies.reviewSetup(image) else { throw ShotError.render }
      await snap(setup, "setup")
      ShotTheme.dark.select()
      movies.tool = .follow
      await snap(setup, "setup-dark")
      setup.setFrame(
        CGRect(origin: setup.frame.origin, size: CGSize(width: 812, height: 532)), display: true)
      guard setup.minSize.width >= 812, setup.minSize.height >= 532 else {
        throw FilmError("setup minimum \(setup.minSize) / \(setup.contentMinSize)")
      }
      await snap(setup, "setup-small")
      movies.endReview()

      let size = CGSize(width: image.width, height: image.height)
      let options = RecordOptions(masks: [
        FilmMask(rect: CGRect(x: 0.075, y: 0.46, width: 0.245, height: 0.092))
      ])
      let capture = try FilmCapture(size: size, options: options, reference: image)
      let context = CIContext(options: [.cacheIntermediates: false])
      let source = CIImage(cgImage: image)
      let start = hostSeconds()
      for index in 0..<32 {
        var pixel: CVPixelBuffer?
        guard
          CVPixelBufferCreate(
            nil, image.width, image.height, kCVPixelFormatType_32BGRA,
            [kCVPixelBufferIOSurfacePropertiesKey as String: [:]] as CFDictionary, &pixel)
            == kCVReturnSuccess,
          let pixel
        else { throw ShotError.render }
        let bar = CIImage(color: CIColor(red: 0.42, green: 0.28, blue: 0.91))
          .cropped(to: CGRect(x: 0, y: 0, width: 44 + index * 46, height: 7))
        context.render(bar.composited(over: source), to: pixel)
        try capture.push(pixel, hostTime: start + Double(index) / 4)
        try await Task.sleep(for: .milliseconds(12))
      }
      guard let take = try await capture.finish(now: start + 8) else { throw ShotError.render }
      let model = try await StudioModel.create(take)
      model.lower = 1.3
      model.upper = 6.2
      model.seek(3.5)
      guard let edit = movies.reviewMovie(model) else { throw ShotError.render }
      try await Task.sleep(for: .milliseconds(480))
      await snap(edit, "studio-dark")
      ShotTheme.light.select()
      await snap(edit, "studio")
      let fixedButton = CGPoint(
        x: edit.frame.midX - edit.frame.minX - 12, y: edit.frame.height - 31)
      for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
        guard
          let e = NSEvent.mouseEvent(
            with: type, location: fixedButton, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: edit.windowNumber,
            context: nil, eventNumber: 1, clickCount: 1, pressure: 1)
        else { throw ShotError.render }
        edit.sendEvent(e)
      }
      try await Task.sleep(for: .milliseconds(230))
      guard model.tool == .fixed else { throw FilmError("剪辑顶部固定打码没有收到点击") }
      model.choose(.watch)
      edit.setFrame(
        CGRect(origin: edit.frame.origin, size: CGSize(width: 856, height: 590)), display: true)
      guard edit.minSize.width >= 856, edit.minSize.height >= 590 else {
        throw FilmError("editor minimum \(edit.minSize) / \(edit.contentMinSize)")
      }
      await snap(edit, "studio-small")
      guard !model.thumbnails.isEmpty else { throw ShotError.render }
      guard edit.frame.width >= 856, setup.frame.width >= 812 else { throw ShotError.render }
      func waitForPreview() async throws {
        let deadline = Date().addingTimeInterval(8)
        try await Task.sleep(for: .milliseconds(100))
        while model.busy && Date() < deadline {
          try await Task.sleep(for: .milliseconds(20))
        }
        guard !model.busy, model.warning.isEmpty else { throw FilmError("更新剪辑预览失败") }
      }
      func historyKey(redo: Bool) async throws {
        let text = redo ? "Z" : "z"
        guard
          let event = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: redo ? [.command, .shift] : [.command],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: edit.windowNumber,
            context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false,
            keyCode: 6)
        else { throw ShotError.render }
        guard edit.performKeyEquivalent(with: event) else {
          throw FilmError(redo ? "窗口未接收 ⇧⌘Z" : "窗口未接收 ⌘Z")
        }
        try await waitForPreview()
      }
      model.cut(keep: true)
      try await waitForPreview()
      guard model.canUndo, !model.canRedo else { throw FilmError("保留片段失败") }
      try await historyKey(redo: false)
      guard model.canRedo, model.time == 3.5, model.lower == 1.3, model.upper == 6.2 else {
        throw FilmError("⌘Z 未恢复剪辑选段与播放位置")
      }
      try await historyKey(redo: true)
      guard model.canUndo, !model.canRedo, abs(model.duration - 4.9) < 0.01 else {
        throw FilmError("⇧⌘Z 未重做剪辑，现长 \(model.duration)，重做可用 \(model.canRedo)")
      }
    }

    static func fixture() throws -> CGImage {
      let r = try Raster(1520, 840)
      let c = r.context
      c.scaleBy(x: 2, y: 2)
      c.translateBy(x: 0, y: 420)
      c.scaleBy(x: 1, y: -1)
      NSGraphicsContext.saveGraphicsState()
      NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: true)
      defer { NSGraphicsContext.restoreGraphicsState() }
      func label(
        _ text: String, _ x: CGFloat, _ y: CGFloat, _ size: CGFloat,
        _ weight: NSFont.Weight = .regular, _ color: NSColor = .black
      ) {
        (text as NSString).draw(
          at: CGPoint(x: x, y: y),
          withAttributes: [
            .font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: color,
          ])
      }
      let ink = NSColor(srgbRed: 0.11, green: 0.12, blue: 0.2, alpha: 1)
      let purple = NSColor(srgbRed: 0.4, green: 0.28, blue: 0.87, alpha: 1)
      c.setFillColor(NSColor.white.cgColor)
      c.fill(CGRect(x: 0, y: 0, width: 760, height: 420))
      label("NORTHWIND  /  北风航空", 60, 43, 16, .bold, purple)
      label("登机牌   BOARDING PASS", 521, 45, 13, .semibold, .gray)
      label("HGH", 57, 88, 54, .bold, ink)
      label("NRT", 584, 88, 54, .bold, ink)
      label("杭州    Hangzhou", 60, 152, 14, .regular, .gray)
      label("东京    Tokyo", 604, 152, 14, .regular, .gray)
      label("✈", 360, 95, 40, .medium, purple)
      label("LIN  /  ALEX", 62, 197, 24, .semibold, ink)
      label("NW 042     ·     14A", 519, 204, 19, .bold, ink)
      for i in 0..<100 {
        c.setFillColor(ink.cgColor)
        c.fill(CGRect(x: 60 + i * 3, y: 320, width: 1 + (i * i / 3) % 3, height: 48))
      }
      label("虚构数据    /    SAMPLE", 550, 337, 13, .semibold, .gray)
      return try r.image()
    }
  }
  import SwiftUI
#endif
