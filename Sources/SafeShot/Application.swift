import ImageIO
import ScreenCaptureKit
import SwiftUI
import UniformTypeIdentifiers

@main enum SafeShotMain {
  @MainActor static func main() {
    let app = NSApplication.shared
    let owner = SafeShotApp()
    app.setActivationPolicy(.accessory)
    app.delegate = owner
    withExtendedLifetime(owner) { app.run() }
  }
}

@MainActor
final class SafeShotApp: NSObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate {
  var item: NSStatusItem!
  let keys = HotKeys()
  var settings: NSWindow?
  var panels: [ShotPanel] = []
  var editor: NSWindow?

  var scrolling: ScrollSession?
  var quick: ShotPanel?
  var dismiss: Timer?
  var pins: [UUID: ShotPanel] = [:]
  var busy = false
  var currentScreen: NSScreen {
    NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main!
  }
  func applicationDidFinishLaunching(_ notification: Notification) {
    UserDefaults.standard.register(defaults: [
      "step": 12, "pad": 4, "preview": true, "seconds": 6, "loupe": true,
    ])
    item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    item.button?.image = NSImage(
      systemSymbolName: "viewfinder", accessibilityDescription: "Safe Shot")
    item.button?.toolTip = "Safe Shot"
    let menu = NSMenu()
    menu.delegate = self
    item.menu = menu
    let main = NSMenu()
    let edit = NSMenu(title: "编辑")
    for (i, name) in ["撤销", "剪切", "复制", "粘贴", "全选"].enumerated() {
      let selector = NSSelectorFromString(["undo:", "cut:", "copy:", "paste:", "selectAll:"][i])
      edit.addItem(withTitle: name, action: selector, keyEquivalent: ["z", "x", "c", "v", "a"][i])
    }
    main.addItem(withTitle: "编辑", action: nil, keyEquivalent: "").submenu = edit
    NSApp.mainMenu = main
    keys.invoke = { [weak self] a in self?.begin(a) }
    keys.start()
    if !UserDefaults.standard.bool(forKey: "introduced") {
      showSettings()
      UserDefaults.standard.set(true, forKey: "introduced")
    }
  }
  func menuNeedsUpdate(_ menu: NSMenu) {
    menu.removeAllItems()
    let header = menu.addItem(withTitle: "Safe Shot", action: nil, keyEquivalent: "")
    header.isEnabled = false
    for a in Action.allCases {
      let key = keys.failed.contains(a) ? "⚠︎" : BindingKey(value: a.shortcut).name
      let m = menu.addItem(
        withTitle: a.title + "      " + key, action: #selector(trigger(_:)), keyEquivalent: "")
      m.image = NSImage(systemSymbolName: a.symbol, accessibilityDescription: nil)
      m.tag = a.id
      m.target = self
    }
    menu.addItem(.separator())
    menu.addItem(withTitle: "打开图片…", action: #selector(openImage), keyEquivalent: "o").target = self
    menu.addItem(withTitle: "设置…", action: #selector(showSettings), keyEquivalent: ",").target =
      self
    menu.addItem(.separator())
    menu.addItem(
      withTitle: "退出 Safe Shot", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
  }
  @objc func trigger(_ sender: NSMenuItem) { if let a = Action(rawValue: sender.tag) { begin(a) } }
  @objc func showSettings() {
    if settings == nil {
      let view = Preferences(keys: keys) { [weak self] a in self?.begin(a) }
      let w = NSWindow(contentViewController: NSHostingController(rootView: view))
      w.styleMask = [.titled, .closable, .miniaturizable]
      w.title = "Safe Shot"
      w.isReleasedWhenClosed = false
      w.center()
      settings = w
    }
    NSApp.activate(ignoringOtherApps: true)
    settings?.makeKeyAndOrderFront(nil)
  }
  @objc func openImage() {
    guard panels.isEmpty, scrolling == nil, !busy else { return }
    if let editor = editor {
      editor.makeKeyAndOrderFront(nil)
      return
    }
    let panel = NSOpenPanel()
    panel.allowedContentTypes = [.png, .jpeg, .tiff, .heic]
    NSApp.activate(ignoringOtherApps: true)
    guard panel.runModal() == .OK, let url = panel.url else { return }
    guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
      let image = CGImageSourceCreateThumbnailAtIndex(
        src, 0,
        [
          kCGImageSourceCreateThumbnailFromImageAlways: true,
          kCGImageSourceCreateThumbnailWithTransform: true,
          kCGImageSourceThumbnailMaxPixelSize: 32000,
        ] as CFDictionary)
    else {
      report(ShotError.render)
      return
    }
    edit(image)
  }
  func report(_ error: Error) {
    NSApp.activate(ignoringOtherApps: true)
    let alert = NSAlert()
    alert.messageText = "Safe Shot"
    alert.informativeText = error.localizedDescription
    alert.window.level = .popUpMenu
    if case ShotError.permission = error {
      alert.addButton(withTitle: "打开系统设置")
      alert.addButton(withTitle: "取消")
      if alert.runModal() == .alertFirstButtonReturn,
        let url = URL(
          string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
      {
        NSWorkspace.shared.open(url)
      }
    } else {
      alert.runModal()
    }
  }
  func begin(_ a: Action) {
    guard !busy, panels.isEmpty, scrolling == nil else { return }
    if let editor = editor {
      editor.makeKeyAndOrderFront(nil)
      NSSound.beep()
      return
    }
    busy = true
    clearQuick()
    settings?.orderOut(nil)
    let active = currentScreen
    Task {
      defer { busy = false }
      do {
        try await Task.sleep(nanoseconds: 180_000_000)
        guard CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess() else {
          throw ShotError.permission
        }
        let content = try await SCShareableContent.excludingDesktopWindows(
          true, onScreenWindowsOnly: true)
        if a == .window {
          try await chooseWindow(content)
          return
        }
        var shots: [(DisplayShot, CGImage)] = []
        for screen in (a == .display ? [active] : NSScreen.screens) {
          let display = try DisplayShot(screen, content: content)
          let img = try await display.take()
          shots.append((display, img))
        }
        NSApp.activate(ignoringOtherApps: true)
        for (d, img) in shots {
          let panel = ShotPanel(d.screen.frame)
          let canvas = CanvasView(img, scale: d.scale)
          canvas.wantLong = a == .scroll
          canvas.focusScreen = { [weak self, weak panel] in
            guard let self = self, let panel = panel else { return }
            for p in self.panels where p !== panel { p.orderOut(nil) }
            self.panels = [panel]

          }
          connect(canvas, display: d)
          panel.contentView = canvas
          panel.escape = { [weak self] in self?.closeCapture() }

          panels.append(panel)
          panel.orderFrontRegardless()
          if a == .display {
            canvas.crop = canvas.bounds
            canvas.presentSelection()
          }
          if d.screen == active {
            panel.makeKey()
            panel.makeFirstResponder(canvas)
          }
        }
      } catch {
        closeCapture()
        report(error)
      }
    }
  }
  func chooseWindow(_ content: SCShareableContent) async throws {
    let windows = content.windows.filter {
      $0.windowLayer == 0 && $0.frame.width > 60 && $0.frame.height > 40
        && $0.owningApplication != nil
        && $0.owningApplication?.processID != ProcessInfo.processInfo.processIdentifier
    }
    guard !windows.isEmpty else { throw ShotError.lost }
    NSApp.activate(ignoringOtherApps: true)
    let alert = NSAlert()
    alert.messageText = "选择要截取的窗口"
    let picker = NSPopUpButton(frame: CGRect(x: 0, y: 0, width: 390, height: 30))
    for (i, w) in windows.enumerated() {
      picker.addItem(
        withTitle: "\(i+1)   \(w.owningApplication?.applicationName ?? "")   \(w.title ?? "")")
    }
    alert.accessoryView = picker
    alert.addButton(withTitle: "截取窗口")
    alert.addButton(withTitle: "取消")
    guard alert.runModal() == .alertFirstButtonReturn else { return }
    let window = windows[picker.indexOfSelectedItem]
    let filter = SCContentFilter(desktopIndependentWindow: window)
    let config = SCStreamConfiguration()
    let density = CGFloat(filter.pointPixelScale)
    config.width = Int((window.frame.width * density).rounded())
    config.height = Int((window.frame.height * density).rounded())
    config.ignoreShadowsSingleWindow = true
    config.showsCursor = UserDefaults.standard.bool(forKey: "pointer")
    let image = try await SCScreenshotManager.captureImage(
      contentFilter: filter, configuration: config)
    edit(image)
  }
  func closeCapture() {
    for p in panels { p.orderOut(nil) }
    panels.removeAll()
    editor?.orderOut(nil)
    editor = nil
    NSCursor.arrow.set()
  }
  func connect(_ c: CanvasView, display: DisplayShot? = nil) {
    c.output = { [weak self, weak c] action in
      guard let self = self, let c = c else { return }
      if action == .cancel {
        self.closeCapture()
        return
      }
      if action == .scroll {
        guard let d = display, c.marks.isEmpty, c.crop.height * c.scale >= 100,
          c.crop.width * c.scale >= 64
        else {
          NSSound.beep()
          return
        }
        let session = ScrollSession(display: d, area: c.crop)
        self.closeCapture()
        self.scrolling = session
        session.onEnd = { [weak self] image in
          self?.scrolling = nil
          if let image = image { self?.edit(image) }
        }
        session.start()
        return
      }
      do {
        let safe = try SafeImage(c.result())
        if action == .save {
          guard try safe.save() else {
            c.window?.makeKeyAndOrderFront(nil)
            return
          }
        } else if action == .copy {
          try safe.copy()
        }
        self.closeCapture()
        if action == .pin {
          self.pin(safe)
        } else if UserDefaults.standard.bool(forKey: "preview") {
          self.preview(safe, action == .copy ? "已复制" : "已保存")
        }
      } catch { self.report(error) }
    }
  }
  func edit(_ image: CGImage) {
    guard panels.isEmpty, scrolling == nil, editor == nil else { return }
    clearQuick()
    let screen = currentScreen.visibleFrame
    let size = CGSize(width: min(1050, screen.width - 48), height: min(810, screen.height - 48))
    let box = CGRect(origin: .zero, size: size)
    let w = NSWindow(
      contentRect: box, styleMask: [.titled, .closable, .miniaturizable, .resizable],
      backing: .buffered, defer: false)
    w.title = "Safe Shot   ·   \(image.width) × \(image.height) px"
    w.isReleasedWhenClosed = false
    w.delegate = self
    let container = NSView(frame: box)
    let scroller = NSScrollView(
      frame: CGRect(x: 0, y: 116, width: size.width, height: size.height - 116))
    scroller.autoresizingMask = [.width, .height]
    scroller.hasVerticalScroller = true
    scroller.hasHorizontalScroller = true
    scroller.allowsMagnification = true
    scroller.minMagnification = 0.25
    scroller.maxMagnification = 6
    scroller.backgroundColor = .underPageBackgroundColor
    let canvas = CanvasView(
      image, scale: max(currentScreen.backingScaleFactor, CGFloat(image.width) / (size.width - 20)),
      fixed: true)
    scroller.documentView = canvas
    container.addSubview(scroller)
    canvas.attachBar(to: container)
    connect(canvas)
    w.contentView = container
    w.contentMinSize = CGSize(width: 670, height: 380)
    editor = w
    NSApp.activate(ignoringOtherApps: true)
    w.center()
    w.makeKeyAndOrderFront(nil)
    w.makeFirstResponder(canvas)
  }
  func windowWillClose(_ notification: Notification) {
    if let w = notification.object as? NSWindow, w === editor { editor = nil }
  }
  func pin(_ safe: SafeImage) {
    let id = UUID()
    let s = currentScreen.visibleFrame
    let factor = max(
      1, CGFloat(safe.image.width) / (s.width * 0.6), CGFloat(safe.image.height) / (s.height * 0.7),
      currentScreen.backingScaleFactor)
    let w = CGFloat(safe.image.width) / factor
    let h = CGFloat(safe.image.height) / factor
    let frame = CGRect(x: s.midX - w / 2, y: s.midY - h / 2, width: w, height: h)
    let panel = ShotPanel(frame)
    panel.level = .floating
    panel.hasShadow = true
    let view = PinnedImage(frame: CGRect(origin: .zero, size: frame.size))
    view.image = NSImage(cgImage: safe.image, size: frame.size)
    view.imageScaling = .scaleProportionallyUpOrDown
    view.toolTip = "拖动移动 · 滚轮缩放 · ⌥ 滚轮调透明度 · 双击或右键关闭"
    view.close = { [weak self] in self?.pins.removeValue(forKey: id)?.orderOut(nil) }
    panel.escape = view.close
    panel.contentView = view
    pins[id] = panel
    panel.orderFrontRegardless()
  }
  func clearQuick() {
    dismiss?.invalidate()
    dismiss = nil
    quick?.orderOut(nil)
    quick = nil
  }
  func countdown(_ hover: Bool) {
    dismiss?.invalidate()
    if !hover {
      dismiss = Timer.scheduledTimer(
        withTimeInterval: Double(UserDefaults.standard.integer(forKey: "seconds")), repeats: false
      ) { [weak self] _ in
        Task { @MainActor in self?.clearQuick() }
      }
    }
  }
  func preview(_ safe: SafeImage, _ title: String) {
    clearQuick()
    let s = currentScreen.visibleFrame
    let p = ShotPanel(CGRect(x: s.maxX - 302, y: s.minY + 14, width: 284, height: 208))
    p.level = .floating
    p.contentView = NSHostingView(
      rootView: QuickView(
        safe: safe, title: title,
        perform: { [weak self] act in
          self?.clearQuick()
          if act == "edit" { self?.edit(safe.image) }
          if act == "pin" { self?.pin(safe) }
          if act == "save" { do { _ = try safe.save() } catch { self?.report(error) } }
        }, hover: { [weak self] in self?.countdown($0) }))
    quick = p
    p.orderFrontRegardless()
    countdown(false)
  }
}
