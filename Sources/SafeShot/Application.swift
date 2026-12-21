import ImageIO
import ScreenCaptureKit
import SwiftUI
import UniformTypeIdentifiers

enum ShotBrand {
  static let name = "Shot42"
  static let githubURL = URL(string: "https://github.com/Answer42Answer/Shot42")!
  static let releasesURL = URL(
    string: "https://github.com/Answer42Answer/homebrew-shot42/releases/latest")!
  static let ossMirrorBaseURL = URL(
    string: "https://answer42.oss-cn-shanghai.aliyuncs.com/shot42/")!

  // The menu bar uses a single-colour drawing with wider gaps at 18 pt.
  static let menuIcon: NSImage? = {
    guard let url = Bundle.main.url(forResource: "Shot42Template", withExtension: "svg"),
      let image = NSImage(contentsOf: url)
    else { return NSImage(systemSymbolName: "viewfinder", accessibilityDescription: name) }
    image.isTemplate = true
    image.accessibilityDescription = name
    return image
  }()
}

enum DockIcon {
  static let key = "showDockIcon"

  static func policy(in defaults: UserDefaults = .standard) -> NSApplication.ActivationPolicy {
    (defaults.object(forKey: key) as? Bool ?? true) ? .regular : .accessory
  }
}

@main enum SafeShotMain {
  @MainActor static func main() {
    let app = NSApplication.shared
    let owner = SafeShotApp()
    // Launch as an agent to avoid flashing an icon for menu-bar-only users.
    // The status item stays registered independently of the activation policy.
    app.setActivationPolicy(DockIcon.policy())
    app.delegate = owner
    withExtendedLifetime(owner) { app.run() }
  }
}

@MainActor
final class SafeShotApp: NSObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate {
  var item: NSStatusItem!
  lazy var movies = MovieController(owner: self)
  lazy var permissionGuide = PermissionGuideController()
  let keys = HotKeys()
  let updates = SoftwareUpdates()
  var settings: NSWindow?
  var panels: [ShotPanel] = []
  var editor: ShotPanel?
  private weak var editorCanvas: CanvasView?

  var scrolling: ScrollSession?
  private var returnToApp: NSRunningApplication?
  var quick: ShotPanel?
  let quickModel = QuickAccessModel()
  private var quickSuspendedForCapture = false
  private weak var quickScreen: NSScreen?
  var dismiss: Timer?
  var remaining: TimeInterval = 0
  var started: TimeInterval?
  var toast: ShotPanel?
  var pins: [UUID: ShotPanel] = [:]
  private var editingPin: UUID?
  enum Presentation { case editor, reveal, passive, restorePin, scrollControls }
  var presentShot: (ShotPanel, Presentation) -> Void = { panel, mode in
    switch mode {
    case .editor:
      if NSApp.isHidden { NSApp.unhide(nil) }
      NSApp.activate(ignoringOtherApps: true)
      panel.makeKeyAndOrderFront(nil)
    case .reveal: panel.reveal()
    case .scrollControls: panel.makeKeyAndOrderFront(nil)
    case .passive, .restorePin: panel.orderFrontRegardless()  // Preserve the user's opacity.
    }
  }
  var busy = false
  #if DEBUG
    var reviewClipboard: NSPasteboard?
  #endif
  private var clipboard: NSPasteboard {
    #if DEBUG
      if let reviewClipboard { return reviewClipboard }
    #endif
    return .general
  }
  var currentScreen: NSScreen {
    let pointer = NSEvent.mouseLocation
    return NSScreen.screens.first(where: { CaptureDisplay.contains(pointer, in: $0.frame) })
      ?? NSScreen.main!
  }
  func applicationDidFinishLaunching(_ notification: Notification) {
    UserDefaults.standard.register(defaults: [
      "corner": 2, "weight": 3, "fontSize": 20, "step": 12, "pad": 4, "preview": true, "seconds": 30,
      "loupe": true, "snapWindows": true,
    ])
    ShotTheme.current().apply()
    MovieWorkspace.purgeAbandoned()
    SafeImage.purgeAbandonedDragFiles()
    QuickVideoPayload.purgeAbandonedFiles()
    item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    item.button?.image = ShotBrand.menuIcon
    item.button?.toolTip = ShotBrand.name
    let menu = NSMenu()
    menu.delegate = self
    item.menu = menu
    installMenus()
    NotificationCenter.default.addObserver(self, selector: #selector(installMenus),
      name: .shotLanguageChanged, object: nil)
    keys.invoke = { [weak self] a in self?.begin(a, fromShortcut: true) }
    #if DEBUG
      if CommandLine.arguments.contains("--ui-review") {
        Task { [self] in await review() }
        return
      }
    #endif
    NotificationCenter.default.addObserver(
      self, selector: #selector(screenChanged),
      name: NSApplication.didChangeScreenParametersNotification, object: nil)
    keys.start()
    updates.start { [weak self] in self?.hasActiveWork ?? true }
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
      TextRecognizer.warmUp()
    }
    let request = CommandLine.arguments.contains("--request-access")
    let showGuide = CommandLine.arguments.contains("--permission-guide")
    if !UserDefaults.standard.bool(forKey: "introduced")
      || CommandLine.arguments.contains("--settings") || request
    {
      showSettings()
      UserDefaults.standard.set(true, forKey: "introduced")
      if request && !CGPreflightScreenCaptureAccess() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in
          _ = CGRequestScreenCaptureAccess()
          guard let self, !CGPreflightScreenCaptureAccess() else { return }
          self.permissionGuide.show(on: self.currentScreen, openSettings: true)
        }
      }
    }
    if showGuide {
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
        guard let self else { return }
        self.permissionGuide.show(on: self.currentScreen, openSettings: false)
      }
    }
  }
  @objc private func installMenus() {
    let main = NSMenu()
    let appMenu = NSMenu()
    appMenu.addItem(withTitle: tr("设置…", "Settings…"), action: #selector(showSettings), keyEquivalent: ",").target =
      self
    addUpdateItem(to: appMenu)
    appMenu.addItem(
      withTitle: tr("退出 Shot42", "Quit Shot42"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    main.addItem(withTitle: ShotBrand.name, action: nil, keyEquivalent: "").submenu = appMenu
    let file = NSMenu()
    file.addItem(withTitle: tr("打开图片或视频…", "Open Image or Video…"), action: #selector(openImage), keyEquivalent: "o").target = self
    file.addItem(
      withTitle: tr("关闭窗口", "Close Window"), action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
    main.addItem(withTitle: tr("文件", "File"), action: nil, keyEquivalent: "").submenu = file
    let edit = NSMenu(title: tr("编辑", "Edit"))
    for (i, name) in [tr("撤销", "Undo"), tr("剪切", "Cut"), tr("复制", "Copy"), tr("粘贴", "Paste"), tr("全选", "Select All")].enumerated() {
      let selector = NSSelectorFromString(["undo:", "cut:", "copy:", "paste:", "selectAll:"][i])
      edit.addItem(withTitle: name, action: selector, keyEquivalent: ["z", "x", "c", "v", "a"][i])
    }
    main.addItem(withTitle: tr("编辑", "Edit"), action: nil, keyEquivalent: "").submenu = edit
    NSApp.mainMenu = main
  }
  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool
  {
    if let modal = sender.modalWindow {
      modal.makeKeyAndOrderFront(nil)
    } else if movies.engaged {
      movies.bringForward()
    } else if let scrolling {
      scrolling.previewPanel.orderFrontRegardless()
      scrolling.panel.orderFrontRegardless()
    } else if let editor {
      sender.activate(ignoringOtherApps: true)
      if editor.isMiniaturized { editor.deminiaturize(nil) }
      editor.makeKeyAndOrderFront(nil)
    } else if !panels.isEmpty {
      presentCapturePanels(at: NSEvent.mouseLocation)
    } else if !busy && panels.isEmpty {
      showSettings()
    }
    return false
  }
  @objc func screenChanged() {
    movies.screenChanged()
    if panels.contains(where: { $0.captureDisplay?.isCurrent == false }) {
      closeCapture()
      feedback(tr("显示器已改变", "Display changed"))
    }
    if let scrolling, !scrolling.source.isCurrent { scrolling.end(scrolling.status.ready) }
  }
  private var hasActiveWork: Bool {
    movies.engaged || busy || !panels.isEmpty || editor != nil || scrolling != nil || !pins.isEmpty
  }

  private func addUpdateItem(to menu: NSMenu) {
    let update = menu.addItem(withTitle: updates.title, action: #selector(SoftwareUpdates.check), keyEquivalent: "")
    update.target = updates
    update.image = NSImage(systemSymbolName: "arrow.triangle.2.circlepath", accessibilityDescription: nil)
  }

  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    if movies.engaged {
      movies.bringForward()
      return .terminateCancel
    }
    guard hasActiveWork else {
      return .terminateNow
    }
    let alert = NSAlert()
    alert.messageText = tr("退出 Shot42？", "Quit Shot42?")
    alert.informativeText = tr("当前截图、未保存的标注和悬浮贴图都将关闭。", "This will close your current capture, unsaved annotations and pinned images.")
    alert.window.level = .popUpMenu
    alert.addButton(withTitle: tr("继续使用", "Keep Working"))
    alert.addButton(withTitle: tr("退出", "Quit"))
    // A modal confirmation must have normal access to Return and Escape.
    keys.scrollKeys.stop()
    if alert.runModal() == .alertSecondButtonReturn { return .terminateNow }
    if let scrolling, !scrolling.ended { bindScrollKeys(scrolling) }
    return .terminateCancel
  }
  func menuNeedsUpdate(_ menu: NSMenu) {
    menu.removeAllItems()
    menu.addItem(.sectionHeader(title: movies.engaged ? tr("录屏", "Recording") : tr("截图", "Screenshot")))
    let commands = movies.engaged ? Action.controls : Action.shots + Action.movies
    for a in commands {
      if a == .recordArea { menu.addItem(.sectionHeader(title: tr("录屏", "Recording"))) }
      let key = BindingKey(value: a.shortcut)
      let conflict = keys.failed.contains(a)
      let m = menu.addItem(
        withTitle: a.title + (conflict ? tr("  ⚠︎ 快捷键冲突", "  ⚠︎ Shortcut conflict") : ""), action: #selector(trigger(_:)),
        keyEquivalent: conflict ? "" : String(key.value.suffix(1)).lowercased())
      m.keyEquivalentModifierMask = key.flags
      m.image = NSImage(systemSymbolName: a.symbol, accessibilityDescription: nil)
      if a == .recordArea {
        m.image = NSImage(systemSymbolName: "record.circle", accessibilityDescription: nil)
      }
      if a == .pauseFilm {
        m.title = movies.paused ? tr("继续录制", "Resume Recording") : tr("暂停录制", "Pause Recording")
        m.isEnabled = movies.canPause
      }
      if a == .stopFilm { m.title = movies.menuTitle }
      m.tag = a.id
      m.target = self
    }
    menu.addItem(.separator())
    let appearance = menu.addItem(withTitle: tr("外观", "Appearance"), action: nil, keyEquivalent: "")
    appearance.image = NSImage(
      systemSymbolName: "circle.lefthalf.filled", accessibilityDescription: nil)
    let choices = NSMenu(title: tr("外观", "Appearance"))
    for theme in ShotTheme.allCases {
      let entry = choices.addItem(
        withTitle: theme.title, action: #selector(selectTheme(_:)), keyEquivalent: "")
      entry.target = self
      entry.representedObject = theme.rawValue
      entry.state = theme == ShotTheme.current() ? .on : .off
      entry.image = NSImage(systemSymbolName: theme.symbol, accessibilityDescription: nil)
    }
    appearance.submenu = choices
    if movies.engaged { return }
    let open = menu.addItem(withTitle: tr("打开图片或视频…", "Open Image or Video…"), action: #selector(openImage), keyEquivalent: "o")
    open.target = self
    open.image = NSImage(systemSymbolName: "photo.on.rectangle.angled", accessibilityDescription: nil)
    let prefs = menu.addItem(withTitle: tr("设置…", "Settings…"), action: #selector(showSettings), keyEquivalent: ",")
    prefs.target = self
    prefs.image = NSImage(systemSymbolName: "gearshape", accessibilityDescription: nil)
    addUpdateItem(to: menu)
    menu.addItem(.separator())
    menu.addItem(
      withTitle: tr("退出 Shot42", "Quit Shot42"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
  }
  @objc private func selectTheme(_ sender: NSMenuItem) {
    guard let value = sender.representedObject as? String else { return }
    ShotTheme(rawValue: value)?.select()
  }
  @objc func trigger(_ sender: NSMenuItem) { if let a = Action(rawValue: sender.tag) { begin(a) } }
  func setDockVisible(_ visible: Bool) -> Bool {
    let policy: NSApplication.ActivationPolicy = visible ? .regular : .accessory
    guard NSApp.activationPolicy() != policy else { return true }
    let restoreFocus = settings?.isKeyWindow == true
    guard NSApp.setActivationPolicy(policy) else { return false }
    // Demoting a foreground app can hide its windows on the next run loop.
    if restoreFocus {
      DispatchQueue.main.async { [weak self] in
        guard let window = self?.settings, window.isVisible || NSApp.isHidden else { return }
        if NSApp.isHidden { NSApp.unhide(nil) }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
      }
    }
    return true
  }

  @objc func showSettings() {
    if movies.engaged {
      movies.bringForward()
      return
    }
    let target = currentScreen
    let creating = settings == nil
    if creating {
      let view = Preferences(
        keys: keys, updates: updates, openImage: { [weak self] in self?.openImage() },
        updateDock: { [weak self] in self?.setDockVisible($0) ?? false },
        openPermissionGuide: { [weak self] in
          guard let self else { return }
          self.permissionGuide.show(on: self.currentScreen, openSettings: true)
        }
      ) { [weak self] a in self?.begin(a) }
      let w = NSWindow(
        contentRect: CGRect(x: 0, y: 0, width: 840, height: 650),
        styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
        backing: .buffered, defer: false)
      w.toolbarStyle = .unified
      w.title = tr("通用", "General")
      w.contentViewController = NSHostingController(rootView: view)
      w.setContentSize(CGSize(width: 840, height: min(650, target.visibleFrame.height - 90)))
      w.collectionBehavior.insert(.moveToActiveSpace)
      w.contentMinSize = CGSize(width: 762, height: 500)
      w.isReleasedWhenClosed = false
      settings = w
    }
    guard let window = settings else { return }
    NSApp.activate(ignoringOtherApps: true)
    if window.isMiniaturized { window.deminiaturize(nil) }
    if !window.styleMask.contains(.fullScreen), creating || window.screen != target {
      let space = target.visibleFrame
      var frame = window.frame
      frame.size.width = min(frame.width, space.width)
      frame.size.height = min(frame.height, space.height)
      frame.origin = CGPoint(
        x: (space.midX - frame.width / 2).rounded(), y: (space.midY - frame.height / 2).rounded())
      window.setFrame(window.constrainFrameRect(frame, to: target), display: true)
    }
    window.makeKeyAndOrderFront(nil)
  }
  @objc func openImage() {
    if movies.engaged {
      movies.bringForward()
      return
    }
    guard panels.isEmpty, scrolling == nil, !busy else { return }
    if let editor = editor {
      editor.makeKeyAndOrderFront(nil)
      return
    }
    let panel = NSOpenPanel()
    panel.allowedContentTypes = [.png, .jpeg, .tiff, .heic, .mpeg4Movie, .quickTimeMovie]
    NSApp.activate(ignoringOtherApps: true)
    guard panel.runModal() == .OK, let url = panel.url else { return }
    loadMedia(url)
  }
  func application(_ sender: NSApplication, open urls: [URL]) {
    if let url = urls.first { loadMedia(url) }
  }
  private func loadMedia(_ url: URL) {
    let ext = url.pathExtension.lowercased()
    if ext == "mp4" || ext == "mov" || ext == "m4v" {
      movies.openExternalVideo(url: url, on: currentScreen)
    } else {
      loadImage(url)
    }
  }
  func loadImage(_ url: URL) {
    guard !movies.engaged, editor == nil, panels.isEmpty, !busy, scrolling == nil else {
      editor?.makeKeyAndOrderFront(nil)
      return
    }
    guard
      let src = CGImageSourceCreateWithURL(
        url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
      let info = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [String: Any],
      let width = info[kCGImagePropertyPixelWidth as String] as? Int,
      let height = info[kCGImagePropertyPixelHeight as String] as? Int
    else {
      report(ShotError.render)
      return
    }
    guard width > 0, height > 0, max(width, height) <= 32000, width <= Raster.limit / height else {
      report(ShotError.large)
      return
    }
    guard
      let image = CGImageSourceCreateThumbnailAtIndex(
        src, 0,
        [
          kCGImageSourceCreateThumbnailFromImageAlways: true,
          kCGImageSourceCreateThumbnailWithTransform: true,
          kCGImageSourceThumbnailMaxPixelSize: max(width, height),
        ] as CFDictionary)
    else {
      report(ShotError.render)
      return
    }
    edit(image)
  }
  func report(_ error: Error) {
    if case ShotError.permission = error {
      permissionGuide.show(on: currentScreen, openSettings: true)
      return
    }
    NSApp.activate(ignoringOtherApps: true)
    let alert = NSAlert()
    alert.messageText = ShotBrand.name
    alert.informativeText = error.localizedDescription
    alert.window.level = .popUpMenu
    alert.runModal()
  }
  func begin(_ a: Action, fromShortcut: Bool = false) {
    if Action.controls.contains(a) {
      if a == .pauseFilm { movies.togglePause() } else { movies.stopOrShow() }
      return
    }
    if movies.engaged {
      movies.bringForward()
      return
    }
    guard !busy, scrolling == nil else { return }
    if !panels.isEmpty {
      if a == .scroll, panels.count == 1, let canvas = panels.first?.contentView as? CanvasView,
        canvas.controls.scroll, !canvas.crop.isEmpty
      {
        if canvas.canStartScroll { canvas.controls.action?(.scroll) } else { feedback(tr("请先撤销标注", "Undo the annotations first")) }
        return
      }
      // A repeated shortcut can recover a hidden picker on another Space.
      // Never discard a selection, annotation, or in-progress drag.
      if let pending = pendingSelection,
        pending != a || !coversCurrentDisplays
      {
        closeCapture(restoreFocus: false)
      } else {
        presentCapturePanels(at: NSEvent.mouseLocation)
        return
      }
    }
    if let editor {
      if a == .scroll, let canvas = editorCanvas, canvas.controls.scroll {
        if canvas.canStartScroll {
          canvas.controls.action?(.scroll)
        } else {
          feedback(tr("请先撤销标注", "Undo the annotations first"))
        }
        return
      }
      NSApp.activate(ignoringOtherApps: true)
      editor.makeKeyAndOrderFront(nil)
      NSSound.beep()
      return
    }
    let active = currentScreen
    busy = true
    suspendQuickForCapture()
    settings?.orderOut(nil)
    returnToApp = nil
    if Action.movies.contains(a) {
      movies.rememberApp()
    } else if let app = NSWorkspace.shared.frontmostApplication,
      app.processIdentifier != ProcessInfo.processInfo.processIdentifier
    {
      returnToApp = app
    }
    Task { [self] in
      defer { busy = false }
      do {
        // Only menu actions have a system menu to wait for.
        if !fromShortcut { try await Task.sleep(nanoseconds: 85_000_000) }
        guard CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess() else {
          throw ShotError.permission
        }
        let content = try await SCShareableContent.excludingDesktopWindows(
          true, onScreenWindowsOnly: true)
        if a == .recordScreen {
          try await movies.prepare(
            screen: active, area: CGRect(origin: .zero, size: active.frame.size), window: nil,
            action: a)
          return
        }
        if a == .window || a == .recordWindow {
          try chooseWindow(content, recording: a == .recordWindow)
          return
        }
        if a == .display {
          let shot = try DisplayShot(active, content: content)
          let image = try await shot.take()
          let area = CGRect(origin: .zero, size: active.frame.size)
          let source = ScrollSource(display: shot, area: area)
          if CaptureDelivery().floating {
            showSelection(image, display: shot)
          } else {
            completeCapture(image, on: active, source: source)
          }
          return
        }
        let snap =
          (a == .area || a == .recordArea || a == .scroll)
          && UserDefaults.standard.bool(forKey: "snapWindows")
        let windows = snap ? orderedWindows(in: content) : []
        let displays = try NSScreen.screens.map {
          try DisplayShot($0, content: content)
        }
        // Start every snapshot before waiting for the first one. Keep all
        // overlays hidden until the last screen has finished capturing.
        let jobs = displays.map { display in
          Task { @MainActor in try await display.take() }
        }
        defer { for job in jobs { job.cancel() } }
        var shots: [(DisplayShot, CGImage)] = []
        for (display, job) in zip(displays, jobs) {
          shots.append((display, try await job.value))
        }
        for (d, img) in shots {
          let panel = ShotPanel(captureScreen: d.screen)
          let canvas = CanvasView(img, scale: d.scale)
          canvas.wantLong = a == .scroll
          canvas.completeOnRelease = a == .area && !CaptureDelivery().floating
          if snap {
            enableWindowPicking(
              on: canvas, panel: panel, screen: d.screen, windows: windows, display: d,
              recording: a == .recordArea)
          }
          bindSelection(canvas, to: panel)
          if a == .recordArea {
            bindRecording(canvas, to: panel, on: d.screen, filter: d.filter)
          } else {
            connect(canvas) { ScrollSource(display: d, area: $0) }
          }
          panel.contentView = canvas
          panel.escape = { [weak self] in self?.closeCapture() }

          panels.append(panel)
        }
        presentCapturePanels(at: NSEvent.mouseLocation)
      } catch {
        closeCapture()
        report(error)
      }
    }
  }
  private var pendingSelection: Action? {
    if let picker = panels.first?.contentView as? WindowPicker {
      return picker.recording ? .recordWindow : .window
    }
    guard let first = panels.first?.contentView as? CanvasView,
      panels.allSatisfy({ ($0.contentView as? CanvasView)?.awaitingSelection == true })
    else { return nil }
    if first.recordRegion != nil { return .recordArea }
    return first.wantLong ? .scroll : .area
  }

  // A display may have been plugged in after the picker was first shown.
  // Rebuild an untouched picker on the next shortcut if coverage changed.
  private var coversCurrentDisplays: Bool {
    let screens = NSScreen.screens
    return screens.count == panels.count && screens.allSatisfy { screen in
      let display = CaptureDisplay(screen)
      return panels.contains { $0.captureDisplay == display }
    }
  }

  func bindSelection(_ canvas: CanvasView, to panel: ShotPanel) {
    canvas.activatePointer = { [weak self, weak canvas] in
      for other in self?.panels ?? [] {
        if let sibling = other.contentView as? CanvasView, sibling !== canvas {
          sibling.clearPointer()
        }
      }
    }
    canvas.routeOutsidePointer = { [weak self, weak panel] screenPoint in
      guard let self else { return }
      guard
        let targetPanel = self.panels.first(where: {
          $0 !== panel
            && CaptureDisplay.contains(screenPoint, in: $0.captureDisplay?.frame ?? $0.frame)
        }), let targetCanvas = targetPanel.contentView as? CanvasView, targetCanvas.crop.isEmpty
      else { return }
      if targetPanel.isVisible && !targetPanel.isKeyWindow {
        targetPanel.makeKey()
        targetPanel.makeFirstResponder(targetCanvas)
      }
      let local = targetCanvas.convert(targetPanel.convertPoint(fromScreen: screenPoint), from: nil)
      targetCanvas.primePointer(at: local)
    }
    canvas.commitScreen = { [weak self, weak panel, weak canvas] in
      guard let self, let panel, self.panels.contains(panel) else { return }
      canvas?.commitScreen = nil
      for other in self.panels where other !== panel { other.orderOut(nil) }
      self.panels = [panel]
      panel.makeFirstResponder(canvas)
    }
  }

  func bindRecording(
    _ canvas: CanvasView, to panel: ShotPanel, on screen: NSScreen, filter: SCContentFilter
  ) {
    canvas.recordRegion = { [weak self, weak canvas, weak panel] rect in
      guard let self, let canvas, let panel, self.panels.contains(panel) else { return }
      // Keep this panel alive and pass its own display filter to recording.
      self.panels.removeAll { $0 === panel }
      self.movies.prepareRegion(rect, on: screen, filter: filter, canvas: canvas, panel: panel)
    }
    canvas.output = { [weak self] _ in self?.closeCapture() }
  }

  // Finish creating every panel before ordering any of them. Give the panel
  // under the pointer focus last, regardless of the system's display order.
  func presentCapturePanels(at pointer: CGPoint) {
    guard let first = panels.first else { return }
    guard pendingSelection != nil else {
      if panels.count == 1 { presentShot(first, .editor) }
      return
    }
    let focused = panels.first {
      CaptureDisplay.contains(pointer, in: $0.captureDisplay?.frame ?? $0.frame)
    } ?? first
    for panel in panels {
      if let display = panel.captureDisplay, panel.frame != display.frame {
        panel.setFrame(display.frame, display: false)
      }
      panel.initialFirstResponder = panel.contentView
      panel.alphaValue = 1
      if panel !== focused {
        (panel.contentView as? CanvasView)?.clearPointer()
        (panel.contentView as? WindowPicker)?.clearHover()
        presentShot(panel, .passive)
      }
    }
    presentShot(focused, .editor)
    guard let view = focused.contentView else { return }
    focused.makeFirstResponder(view)
    let point = view.convert(focused.convertPoint(fromScreen: pointer), from: nil)
    (view as? CanvasView)?.primePointer(at: point)
    (view as? WindowPicker)?.track(point)
  }

  // Keep the screen snapshot still while the user adjusts or annotates in place.
  // The isolated window pixels apply only while its original rectangle is selected.
  func showSelection(
    _ desktop: CGImage, display: DisplayShot, window: (CGImage, ScrollSource)? = nil
  ) {
    let panel = ShotPanel(captureScreen: display.screen)
    let canvas = CanvasView(desktop, scale: display.scale)
    connect(canvas) { ScrollSource(display: display, area: $0) }
    panel.contentView = canvas
    panel.escape = { [weak self] in self?.closeCapture() }
    panels = [panel]
    if let (image, source) = window {
      canvas.selectWindow(image, source: source)
    } else {
      canvas.selectFullScreen()
    }
    panel.initialFirstResponder = canvas
    presentShot(panel, .editor)
    panel.makeFirstResponder(canvas)
  }

  func takeWindow(
    _ window: CaptureWindow, on screen: NSScreen,
    display: DisplayShot? = nil, background: CGImage? = nil, startScrolling: Bool = false
  ) async throws {
    let filter = SCContentFilter(desktopIndependentWindow: window.source)
    let config = SCStreamConfiguration()
    let density = CGFloat(filter.pointPixelScale)
    config.width = Int((window.frame.width * density).rounded())
    config.height = Int((window.frame.height * density).rounded())
    config.ignoreShadowsSingleWindow = true
    config.showsCursor = !startScrolling && UserDefaults.standard.bool(forKey: "pointer")
    let image = try await SCScreenshotManager.captureImage(
      contentFilter: filter, configuration: config)
    let space = ScreenSpace(
      frame: screen.frame, primaryHeight: NSScreen.screens.first?.frame.height ?? 0)
    // Keep the window-only filter. A display crop could expose other windows in front of it.
    let spec = ScrollStreamSpec(
      filter: filter, sourceRect: nil, streamWidth: config.width, streamHeight: config.height,
      trimRegion: nil, ignoreShadowsSingleWindow: true)
    let source = ScrollSource(screen: screen, area: space.local(window.frame), streamSpec: spec) {
      config.showsCursor = false
      return try await SCScreenshotManager.captureImage(
        contentFilter: filter, configuration: config)
    }
    if startScrolling {
      startScroll(source, firstFrame: image, canReturn: false)
      return
    }
    let bounds = CGRect(origin: .zero, size: screen.frame.size)
    if CaptureDelivery().floating, let display, bounds.contains(source.area),
      abs(source.area.width * display.scale - CGFloat(image.width)) < 1,
      abs(source.area.height * display.scale - CGFloat(image.height)) < 1
    {
      let desktop: CGImage
      if let background { desktop = background } else { desktop = try await display.take() }
      showSelection(desktop, display: display, window: (image, source))
    } else if CaptureDelivery().floating {
      // Spanning windows cannot be cropped on one display without clipping.
      showEditor(image, on: screen, source: source, freshCapture: true)
    } else {
      completeCapture(image, on: screen, source: source)
    }
  }

  func completeCapture(
    _ image: CGImage, crop: CGRect? = nil, scale: CGFloat = 1, on screen: NSScreen,
    source: ScrollSource? = nil, delivery: CaptureDelivery = CaptureDelivery()
  ) {
    let rect = crop ?? CGRect(x: 0, y: 0, width: image.width, height: image.height)
    do {
      let safe = try SafeImage(source: image, crop: rect, scale: scale, marks: [], watermark: .current)
      closeCapture(restoreFocus: false)
      let title = try? delivery.deliver(safe, to: clipboard)
      if delivery.floating || title == nil {
        // Screen and window captures are still inside the capture task here.
        // Use the internal transition, not the public busy guard for unrelated edits.
        showEditor(safe.image, on: screen, layers: safe.stampLayers, source: source)
        if title == nil { feedback(tr("复制失败", "Copy failed")) }
      } else if let title {
        returnFocus()
        if delivery.preview { preview(safe, title, on: screen) } else { feedback(title) }
      }
    } catch {
      if let editor { presentShot(editor, .editor) } else { closeCapture() }
      report(error)
    }
  }

  private func returnFocus() {
    if NSApp.isActive { returnToApp?.activate(options: []) }
    returnToApp = nil
  }

  func closeCapture(restoreFocus: Bool = true) {
    for p in panels { p.orderOut(nil) }
    panels.removeAll()
    editor?.orderOut(nil)
    editor = nil
    editorCanvas = nil
    restorePin()
    NSCursor.arrow.set()
    if restoreFocus {
      resumeQuickAfterCapture()
      returnFocus()
    }
  }
  private func bindScrollKeys(_ session: ScrollSession) {
    let registered = keys.scrollKeys.start { [weak session] key in session?.handle(key) }
    session.status.panelKeysOnly = !registered
    session.onWillEnd = { [weak keys] in keys?.scrollKeys.stop() }
  }

  func startScroll(_ source: ScrollSource, firstFrame: CGImage? = nil, canReturn: Bool = true) {
    guard source.isCurrent else {
      feedback(tr("显示器已改变", "Display changed"))
      return
    }
    let backTitle =
      (!canReturn || firstFrame == nil)
      ? nil : (editor == nil ? tr("返回选区", "Back to selection") : tr("返回大图", "Back to editor"))
    let session = ScrollSession(source: source, backTitle: backTitle)
    // Retain the original editor while stitching so cancel restores the same placement and zoom.
    if canReturn, let editor {
      editor.orderOut(nil)
    } else if canReturn, firstFrame != nil, let selection = panels.first {
      selection.orderOut(nil)
    } else {
      closeCapture(restoreFocus: false)
    }
    scrolling = session
    session.onEnd = { [weak self, weak session] image in
      guard let self, let session, self.scrolling === session else { return }
      self.scrolling = nil
      if session.exitRequested {
        self.closeCapture()
      } else if let image {
        self.completeCapture(image, on: source.screen)
      } else if let editor = self.editor {
        self.presentShot(editor, .editor)
      } else if let selection = self.panels.first {
        self.presentShot(selection, .editor)
        selection.makeFirstResponder(selection.contentView)
      } else {
        self.returnFocus()
      }
    }
    bindScrollKeys(session)
    session.panel.acceptsKeys = session.status.panelKeysOnly
    presentShot(session.shade, .reveal)
    presentShot(session.previewPanel, .passive)
    presentShot(session.panel, session.status.panelKeysOnly ? .scrollControls : .passive)
    if !session.status.panelKeysOnly {
      let targetApp = returnToApp
      if NSApp.isActive { targetApp?.activate(options: []) }
      DispatchQueue.main.async { [weak self] in
        guard let self, self.scrolling === session, !session.status.panelKeysOnly, NSApp.isActive
        else { return }
        targetApp?.activate(options: [])
      }
    }
    session.start(firstFrame: firstFrame)
  }

  func connect(
    _ c: CanvasView, source: ScrollSource? = nil,
    region: ((CGRect) -> ScrollSource)? = nil
  ) {
    c.output = { [weak self, weak c] action in
      guard let self, let c, self.scrolling == nil else { return }
      // Ignore late events from a previous editor after switching between pins.
      if c.fixed {
        guard let editor = self.editor, c.window === editor else { return }
      } else if !self.panels.contains(where: { $0 === c.window }) {
        return
      }
      if action == .cancel {
        self.closeCapture()
        return
      }
      if action == .capture {
        guard !c.crop.isEmpty, let target = region?(c.crop) else { return }
        self.completeCapture(
          c.source, crop: c.crop, scale: c.scale, on: target.screen,
          source: target)
        return
      }
      if action == .studioBackground {
        do {
          let first = try c.selectionImage()
          let transferred = c.previewLayers ?? PreviewLayers(
            image: first, scale: c.scale, marks: [], watermark: c.controls.watermark,
            background: c.controls.background)
          let display = c.window?.screen
          let scrollSrc = c.selectedWindow ?? region?(c.crop)
          self.closeCapture()
          self.showEditor(
            first, on: display, layers: transferred, source: scrollSrc, freshCapture: true,
            openBackground: true)
        } catch { self.report(error) }
        return
      }
      if action == .scroll {
        guard c.canStartScroll else {
          if c.fixed { self.feedback(tr("请先撤销标注", "Undo the annotations first")) } else { NSSound.beep() }
          return
        }
        if c.fixed, c.controls.scroll, let source {
          self.startScroll(source, firstFrame: c.source, canReturn: true)
        } else if let target = c.selectedWindow ?? region?(c.crop) {
          do {
            let first = try c.selectionImage()
            self.startScroll(target, firstFrame: first, canReturn: !c.wantLong)
          } catch { self.report(error) }
        }
        return
      }
      do {
        let safe = try c.result()
        if action == .save {
          guard try safe.save() else {
            c.window?.makeKeyAndOrderFront(nil)
            return
          }
        } else if action == .copy {
          try safe.copy(to: self.clipboard)
        }
        // Replace the hidden pin only after rendering and any requested export succeed.
        if let id = self.editingPin, let view = self.pins[id]?.contentView as? PinnedImage {
          view.update(safe, layers: c.previewLayers)
          self.closeCapture()
          if action != .pin { self.feedback(action == .copy ? tr("已复制并更新贴图", "Copied and updated pin") : tr("已保存并更新贴图", "Saved and updated pin")) }
          return
        }
        let screen = c.window?.screen
        let anchor = c.fixed ? nil : c.window?.convertToScreen(c.convert(c.crop, to: nil))
        let layers = c.previewLayers
        // Copy the final, rendered selection only. Save and pin are also confirmations.
        var copyFailed = false
        if (!c.fixed || c.freshCapture), action != .copy, CaptureDelivery().autoCopy {
          do { try safe.copy(to: self.clipboard) } catch { copyFailed = true }
        }
        self.closeCapture()
        if action == .pin {
          self.pin(safe, layers: layers, on: screen, anchor: anchor)
          if copyFailed { self.feedback(tr("复制失败", "Copy failed")) }
        } else if copyFailed {
          self.preview(safe, tr("已保存，复制失败", "Saved, but copy failed"), on: screen, layers: layers)
        } else if CaptureDelivery().preview {
          self.preview(safe, action == .copy ? tr("已复制", "Copied") : tr("已保存", "Saved"), on: screen, layers: layers)
        } else {
          self.feedback(action == .copy ? tr("已复制", "Copied") : tr("已保存", "Saved"))
        }
      } catch { self.report(error) }
    }
  }
  func edit(
    _ image: CGImage, on target: NSScreen? = nil, layers: PreviewLayers? = nil,
    fromPin id: UUID? = nil
  ) {
    guard panels.isEmpty, scrolling == nil, !busy, !movies.engaged else { return }
    if let active = editor {
      presentShot(active, .editor)
      return
    }
    showEditor(image, on: target, layers: layers, fromPin: id)
  }

  private func showEditor(
    _ image: CGImage, on target: NSScreen?, layers: PreviewLayers? = nil,
    fromPin id: UUID? = nil, source: ScrollSource? = nil, freshCapture: Bool = false,
    openBackground: Bool = false
  ) {
    guard image.height > 0, image.width <= Raster.limit / image.height else {
      report(ShotError.large)
      return
    }
    let display =
      target.flatMap { screen in NSScreen.screens.first { $0 == screen } } ?? currentScreen
    let scale = layers?.scale ?? display.backingScaleFactor
    let canvas = CanvasView(layers?.image ?? image, scale: scale, fixed: true)
    canvas.freshCapture = freshCapture
    canvas.controls.editingPin = id != nil
    canvas.controls.scroll = source != nil && canvas.canStartScroll
    if let layers {
      canvas.restore(layers.marks)
      canvas.controls.watermark = layers.watermark ?? Watermark()
      canvas.controls.background = layers.background
    } else if id != nil {
      canvas.controls.watermark = Watermark()
    }
    connect(canvas, source: source)
    let w = ImageStudioLayout.makeWindow(
      for: canvas, on: display,
      initialSidebarOpen: openBackground || canvas.controls.background.isActive || id == nil,
      floating: id != nil)
    w.delegate = self
    w.escape = { [weak self, weak w] in
      guard let w, self?.editor === w else { return }
      self?.closeCapture()
    }
    editor = w
    editorCanvas = canvas
    editingPin = id
    if let id { pins[id]?.orderOut(nil) }
    presentShot(w, .editor)
  }
  func windowWillClose(_ notification: Notification) {
    if let w = notification.object as? NSWindow, w === editor {
      editor = nil
      editorCanvas = nil
      restorePin()
      returnFocus()
    }
  }
  private func restorePin() {
    guard let id = editingPin else { return }
    editingPin = nil
    if let panel = pins[id] { presentShot(panel, .restorePin) }
  }
  func pin(
    _ safe: SafeImage, layers: PreviewLayers? = nil, on screen: NSScreen? = nil,
    anchor: CGRect? = nil
  ) {
    let id = UUID()
    let display = screen ?? currentScreen
    let s = display.visibleFrame
    let maxWidth = s.width * (anchor == nil ? 0.6 : 1)
    let maxHeight = s.height * (anchor == nil ? 0.7 : 1)
    let factor = max(
      display.backingScaleFactor, CGFloat(safe.image.width) / maxWidth,
      CGFloat(safe.image.height) / maxHeight)
    let w = CGFloat(safe.image.width) / factor
    let h = CGFloat(safe.image.height) / factor
    let center = anchor ?? s
    let halo = PinnedImage.defaultHaloInset
    let imgW = max(28, w)
    let imgH = max(28, h)
    let imgX = max(s.minX, min(s.maxX - imgW, center.midX - imgW / 2))
    let imgY = max(s.minY, min(s.maxY - imgH, center.midY - imgH / 2))
    let frame = CGRect(
      x: imgX - halo, y: imgY - halo,
      width: imgW + 2 * halo, height: imgH + 2 * halo)
    let panel = ShotPanel(frame)
    panel.level = .floating
    panel.hasShadow = false
    let view = PinnedImage(frame: CGRect(origin: .zero, size: frame.size))
    view.haloInset = halo
    view.update(safe, layers: layers, initialSize: CGSize(width: w, height: h))
    view.toolTip = tr("拖动移动 · 滚轮缩放 · ⌥ 滚轮调透明度 · 点铅笔编辑贴图", "Drag to move · Scroll to zoom · ⌥ scroll for opacity · Click the pencil to edit")
    view.edit = { [weak self, weak view] in
      guard let self, let view, let image = view.pixels, let panel = self.pins[id] else { return }
      self.edit(image, on: panel.screen, layers: view.layers, fromPin: id)
    }
    view.close = { [weak self] in self?.pins.removeValue(forKey: id)?.orderOut(nil) }
    panel.escape = view.close
    panel.contentView = view
    pins[id] = panel
    presentShot(panel, .reveal)
  }
  func feedback(_ title: String) {
    toast?.orderOut(nil)
    let screen = currentScreen.visibleFrame
    let p = ShotPanel(CGRect(x: screen.midX - 70, y: screen.minY + 48, width: 140, height: 60))
    p.level = .floating
    p.ignoresMouseEvents = true
    p.contentView = NSHostingView(
      rootView: Label(title, systemImage: "checkmark.circle.fill").font(.body.bold()).padding()
        .shotGlass(22, solid: NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency)
        .padding(6))
    toast = p
    presentShot(p, .reveal)
    Task { [weak self, weak p] in
      try? await Task.sleep(for: .milliseconds(1050))
      guard let self, let p, self.toast === p else { return }
      p.dismissAnimated()
      self.toast = nil
    }
  }
  func suspendQuickForCapture() {
    dismiss?.invalidate()
    dismiss = nil
    started = nil
    guard let quick, !quickModel.items.isEmpty else { return }
    quickSuspendedForCapture = true
    quick.orderOut(nil)
  }

  func resumeQuickAfterCapture() {
    guard quickSuspendedForCapture else { return }
    quickSuspendedForCapture = false
    guard let quick, !quickModel.items.isEmpty else { return }
    presentShot(quick, .passive)
    if !quickModel.isCollapsed { countdown(false) }
  }

  func clearQuick() {
    quickSuspendedForCapture = false
    started = nil
    dismiss?.invalidate()
    dismiss = nil
    quickModel.removeAll()
    quick?.dismissAnimated()
    quick = nil
    quickScreen = nil
  }

  func countdown(_ hover: Bool) {
    dismiss?.invalidate()
    dismiss = nil
    let now = ProcessInfo.processInfo.systemUptime
    if let started { remaining = max(0.1, remaining - (now - started)) }
    started = nil
    guard !hover, !quickModel.isCollapsed, !quickSuspendedForCapture, let quick,
      !quickModel.items.isEmpty
    else { return }
    started = now
    dismiss = Timer.scheduledTimer(withTimeInterval: remaining, repeats: false) {
      [weak self, weak quick] _ in
      Task { @MainActor in
        guard let self, let quick, self.quick === quick, self.started != nil,
          !self.quickModel.isCollapsed
        else { return }
        self.clearQuick()
      }
    }
  }

  private func updateQuickPanelFrame(on screen: NSScreen? = nil) {
    guard let quick, !quickModel.items.isEmpty else { return }
    let display = screen ?? quickScreen ?? currentScreen
    let targetFrame = QuickAccessModel.panelFrame(
      itemCount: quickModel.items.count, corner: quickModel.corner,
      visibleFrame: display.visibleFrame)
    if quick.frame != targetFrame {
      quick.setFrame(targetFrame, display: true, animate: false)
    }
  }

  private func handleQuickAction(id: UUID, action: String) {
    if action == "closeAll" {
      clearQuick()
      return
    }
    guard let item = quickModel.items.first(where: { $0.id == id }) else { return }
    let display = item.screen ?? quickScreen ?? currentScreen
    if let video = item.video {
      if item.isBusy && action != "close" { return }
      switch action {
      case "copy":
        do {
          let persistentURL = try QuickVideoPayload.stageDeliveryCopy(
            from: video.fileURL, isGIF: video.isGIF)
          clipboard.clearContents()
          clipboard.writeObjects([persistentURL as NSURL])
          quickModel.flash(
            video.isGIF ? tr("GIF 已复制", "GIF copied") : tr("视频已复制", "Video copied"),
            kind: .success, for: id)
        } catch {
          quickModel.flash(tr("复制失败", "Copy failed"), kind: .error, for: id)
        }
      case "save":
        countdown(true)
        let panel = NSSavePanel()
        let ext = video.isGIF ? "gif" : "mp4"
        panel.allowedContentTypes = [video.isGIF ? .gif : .mpeg4Movie]
        panel.level = .popUpMenu
        panel.nameFieldStringValue =
          ShotBrand.name + " "
          + Date.now.formatted(.iso8601.year().month().day().time(includingFractionalSeconds: false))
          .replacingOccurrences(of: ":", with: "-") + "." + ext
        panel.directoryURL = ExportSettings.directory
        if panel.runModal() == .OK, let dest = panel.url {
          do {
            let fm = FileManager.default
            if fm.fileExists(atPath: dest.path) { try fm.removeItem(at: dest) }
            try fm.copyItem(at: video.fileURL, to: dest)
            quickModel.flash(tr("已保存", "Saved"), kind: .success, for: id)
          } catch { report(error) }
        }
        countdown(false)
      case "gif":
        guard !video.isGIF, !item.isBusy else { return }
        countdown(true)
        quickModel.flash(tr("正在转 GIF…", "Exporting GIF…"), kind: .loading, for: id)
        let preset =
          GIFPreset(rawValue: UserDefaults.standard.string(forKey: "filmGIFPreset") ?? "")
          ?? .standard
        Task { @MainActor [weak self] in
          guard let self else { return }
          do {
            let edits = FilmEdits(duration: video.duration, audio: [])
            let mix = try await FilmMix.make(video.take, edits)
            let gifURL = video.take.workspace.folder.appendingPathComponent(
              "quick-" + UUID().uuidString + ".gif")
            try await GIFExporter.export(mix: mix, preset: preset, to: gifURL)
            let persistentURL = try QuickVideoPayload.stageDeliveryCopy(from: gifURL, isGIF: true)
            if let idx = self.quickModel.items.firstIndex(where: { $0.id == id }) {
              self.quickModel.items[idx].video?.fileURL = persistentURL
              self.quickModel.items[idx].video?.isGIF = true
            }
            self.clipboard.clearContents()
            self.clipboard.writeObjects([persistentURL as NSURL])
            self.quickModel.flash(tr("GIF 已复制", "GIF copied"), kind: .success, for: id)
          } catch {
            self.quickModel.flash(tr("转换失败", "GIF failed"), kind: .error, for: id)
          }
          self.countdown(false)
        }
      case "openExternal":
        let target = (try? QuickVideoPayload.stageDeliveryCopy(from: video.fileURL, isGIF: video.isGIF)) ?? video.fileURL
        NSWorkspace.shared.open(target)
      case "edit":
        quickModel.remove(id)
        if quickModel.items.isEmpty {
          clearQuick()
        } else {
          updateQuickPanelFrame()
        }
        movies.openEditor(with: video.take, on: display)
      case "close":
        quickModel.remove(id)
        if quickModel.items.isEmpty {
          clearQuick()
        } else {
          updateQuickPanelFrame()
        }
      default:
        break
      }
      return
    }
    switch action {
    case "copy":
      do {
        try item.safe.copy(to: clipboard)
        quickModel.flash(tr("已复制", "Copied"), for: id)
      } catch { report(error) }
    case "save":
      countdown(true)
      do {
        if try item.safe.save() {
          quickModel.flash(tr("已保存", "Saved"), for: id)
        }
      } catch { report(error) }
      countdown(false)
    case "ocr":
      countdown(true)
      let image = item.safe.image
      let scale = display.backingScaleFactor
      let pointSize = CGSize(width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale)
      Task { @MainActor [weak self] in
        guard let self else { return }
        do {
          let result = try await TextRecognizer.recognize(in: image, pointSize: pointSize)
          let text = result.formattedText(joinLines: false).trimmingCharacters(in: .whitespacesAndNewlines)
          if text.isEmpty {
            self.quickModel.flash(tr("未识别到文字", "No text found"), kind: .error, for: id)
          } else {
            self.clipboard.clearContents()
            self.clipboard.setString(text, forType: .string)
            self.quickModel.flash(tr("文字已复制", "Text copied"), kind: .success, for: id)
          }
        } catch {
          self.quickModel.flash(tr("识别失败", "OCR failed"), kind: .error, for: id)
        }
        self.countdown(false)
      }
    case "close":
      quickModel.remove(id)
      if quickModel.items.isEmpty {
        clearQuick()
      } else {
        updateQuickPanelFrame()
      }
    case "edit":
      quickModel.remove(id)
      if quickModel.items.isEmpty {
        clearQuick()
      } else {
        updateQuickPanelFrame()
      }
      edit(
        item.safe.image, on: display,
        layers: item.layers ?? PreviewLayers(
          image: item.safe.image, scale: display.backingScaleFactor, marks: []))
    case "pin":
      quickModel.remove(id)
      if quickModel.items.isEmpty {
        clearQuick()
      } else {
        updateQuickPanelFrame()
      }
      pin(item.safe, layers: item.layers, on: display)
    default:
      break
    }
  }

  func previewVideo(
    _ take: FilmTake, fileURL: URL, poster: CGImage, duration: Double, isGIF: Bool,
    on screen: NSScreen? = nil
  ) {
    guard
      let safe = try? SafeImage(
        source: poster, crop: CGRect(x: 0, y: 0, width: poster.width, height: poster.height),
        scale: 1, marks: [])
    else {
      movies.openEditor(with: take, on: screen)
      return
    }
    let display = screen ?? currentScreen
    quickScreen = display
    quickSuspendedForCapture = false
    quickModel.corner = CaptureDelivery().corner
    quickModel.onAction = { [weak self] id, action in
      self?.handleQuickAction(id: id, action: action)
    }
    quickModel.onHoverChanged = { [weak self] hovering in
      self?.countdown(hovering)
    }
    quickModel.onCollapseChanged = { [weak self] collapsed in
      guard let self else { return }
      self.countdown(collapsed)
    }
    quickModel.onLayoutChanged = { [weak self] in
      self?.updateQuickPanelFrame()
    }
    let payload = QuickVideoPayload(
      take: take, fileURL: fileURL, duration: duration, isGIF: isGIF)
    let item = QuickItem(safe: safe, layers: nil, screen: display, video: payload)
    quickModel.push(item)

    let frame = QuickAccessModel.panelFrame(
      itemCount: quickModel.items.count, corner: quickModel.corner,
      visibleFrame: display.visibleFrame)
    if let existing = quick {
      existing.setFrame(frame, display: true, animate: false)
      presentShot(existing, .reveal)
    } else {
      let p = ShotPanel(frame)
      p.level = .floating
      p.styleMask.insert(.nonactivatingPanel)
      let host = QuickHostingView(
        rootView: QuickView(model: quickModel) { [weak self] action in
          if let top = self?.quickModel.items.first {
            self?.handleQuickAction(id: top.id, action: action)
          }
        })
      host.model = quickModel
      p.contentView = host
      quick = p
      presentShot(p, .reveal)
    }
    let configured = UserDefaults.standard.integer(forKey: "seconds")
    remaining = Double(max(12, min(120, configured == 0 ? 30 : configured)))
    countdown(false)
  }

  func preview(
    _ safe: SafeImage, _ title: String, on screen: NSScreen? = nil, layers: PreviewLayers? = nil
  ) {
    let layers = layers ?? safe.stampLayers
    let display = screen ?? currentScreen
    quickScreen = display
    quickSuspendedForCapture = false
    quickModel.corner = CaptureDelivery().corner
    quickModel.onAction = { [weak self] id, action in
      self?.handleQuickAction(id: id, action: action)
    }
    quickModel.onHoverChanged = { [weak self] hovering in
      self?.countdown(hovering)
    }
    quickModel.onCollapseChanged = { [weak self] collapsed in
      guard let self else { return }
      if collapsed {
        self.countdown(true)
      } else {
        self.countdown(false)
      }
    }
    quickModel.onLayoutChanged = { [weak self] in
      self?.updateQuickPanelFrame()
    }
    let item = QuickItem(safe: safe, layers: layers, screen: display)
    quickModel.push(item)

    let frame = QuickAccessModel.panelFrame(
      itemCount: quickModel.items.count, corner: quickModel.corner,
      visibleFrame: display.visibleFrame)
    if let existing = quick {
      existing.setFrame(frame, display: true, animate: false)
      presentShot(existing, .reveal)
    } else {
      let p = ShotPanel(frame)
      p.level = .floating
      p.styleMask.insert(.nonactivatingPanel)
      let host = QuickHostingView(
        rootView: QuickView(model: quickModel) { [weak self] action in
          if let top = self?.quickModel.items.first {
            self?.handleQuickAction(id: top.id, action: action)
          }
        })
      host.model = quickModel
      p.contentView = host
      quick = p
      presentShot(p, .reveal)
    }
    let configured = UserDefaults.standard.integer(forKey: "seconds")
    remaining = Double(max(5, min(120, configured == 0 ? 30 : configured)))
    countdown(false)
  }
}
