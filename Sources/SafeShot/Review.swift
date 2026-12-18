#if DEBUG
  import AppKit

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
        NSApp.appearance = NSAppearance(named: .aqua)
        NSApp.activate(ignoringOtherApps: true)
        showSettings()
        guard let settings else { throw ShotError.render }
        await snap(settings, "general")
        NotificationCenter.default.post(name: .init("ReviewTab"), object: 3)
        await snap(settings, "privacy")
        NSApp.appearance = NSAppearance(named: .darkAqua)
        await snap(settings, "privacy-dark")
        NotificationCenter.default.post(name: .init("ReviewTab"), object: 4)
        await snap(settings, "shortcuts")
        NSApp.appearance = NSAppearance(named: .aqua)
        for (page, name) in [
          (1, "capture"), (2, "annotations"), (5, "preview-settings"), (6, "export"), (7, "about"),
        ] {
          NotificationCenter.default.post(name: .init("ReviewTab"), object: page)
          await snap(settings, name)
        }
        NSApp.appearance = NSAppearance(named: .darkAqua)
        settings.orderOut(nil)
        let sample = try Self.fixture()
        edit(sample)
        guard let editor,
          let scroll = editor.contentView?.subviews.compactMap({ $0 as? NSScrollView }).first,
          let canvas = scroll.documentView as? CanvasView
        else { throw ShotError.render }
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
        NSApp.appearance = NSAppearance(named: .aqua)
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
        if CommandLine.arguments.contains("--web") {
          try await WebReview.run(publicSite: false, log: line)
          do { try await WebReview.run(publicSite: true, log: line) } catch {
            line("WEB public error: \(error)")
          }
        }
        line("DONE")
      } catch { line("FAIL \(error)") }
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
