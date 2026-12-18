import AVFoundation
import AppKit
import ScreenCaptureKit
import SwiftUI

// AppKit may pass an uppercase Z with Shift. Keep history shortcuts local
// to the video editor, even when SwiftUI misses the shifted equivalent.
private final class MovieWindow: NSWindow {
  weak var studio: StudioModel?
  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
    guard let studio, attachedSheet == nil,
      modifiers == [.command] || modifiers == [.command, .shift],
      event.charactersIgnoringModifiers?.lowercased() == "z"
    else { return super.performKeyEquivalent(with: event) }
    if !studio.busy {
      if modifiers.contains(.shift) { studio.redo() } else { studio.undo() }
    }
    return true
  }
}

@MainActor final class MovieController: NSObject, ObservableObject, NSWindowDelegate {
  enum Phase {
    case idle, setup, authorizing, countdown, starting, recording, paused, finishing, review
  }
  unowned let owner: SafeShotApp
  @Published private(set) var phase = Phase.idle
  @Published var options = RecordOptions()
  @Published var tool = ShieldTool.watch
  @Published var remaining = 0
  @Published var received = Set<SoundSource>()
  @Published var elapsed = 0.0
  @Published var message = ""
  @Published private(set) var trackingHold = false
  private(set) var target: CaptureTarget?
  private(set) var poster: CGImage?
  private var window: NSWindow?
  private var control: ShotPanel?
  private var outline: ShotPanel?
  private var maskPlane: ShotPanel?
  private var selectionFrame = CGRect.zero
  private var session: FilmCapture?
  private var launch: Task<Void, Never>?
  private var timer: Timer?
  private var since = 0.0
  private var previousApp: NSRunningApplication?
  private var studio: StudioModel?
  private var closing = false
  var engaged: Bool { phase != .idle }
  var paused: Bool { phase == .paused }
  var canPause: Bool { phase == .recording || paused }
  var menuTitle: String {
    switch phase {
    case .review: return "显示录屏编辑器"
    case .setup, .authorizing: return "显示录屏设置"
    case .countdown: return "取消倒计时"
    case .finishing: return "正在整理视频…"
    case .starting: return "取消启动"
    default: return "停止录制"
    }
  }
  init(owner: SafeShotApp) { self.owner = owner }
  func select(screen: NSScreen, area: CGRect?, window: SCWindow?, action: Action) {
    owner.busy = true
    Task {
      defer { owner.busy = false }
      do { try await prepare(screen: screen, area: area, window: window, action: action) } catch {
        owner.report(error)
      }
    }
  }
  func rememberApp() {
    let current = NSWorkspace.shared.frontmostApplication
    previousApp =
      current?.processIdentifier == ProcessInfo.processInfo.processIdentifier ? nil : current
  }
  func prepare(screen: NSScreen, area: CGRect?, window source: SCWindow?, action: Action)
    async throws
  {
    let content = try await SCShareableContent.excludingDesktopWindows(
      true, onScreenWindowsOnly: false)
    let display = try DisplayShot(screen, content: content)
    let filter: SCContentFilter
    let size: CGSize
    var name = action.title
    let selected: CGRect
    let space = ScreenSpace(
      frame: screen.frame, primaryHeight: NSScreen.screens.first!.frame.height)
    if let source {
      guard
        let live = content.windows.first(where: { $0.windowID == source.windowID && $0.isOnScreen })
      else { throw ShotError.lost }
      filter = SCContentFilter(desktopIndependentWindow: live)
      size = try CaptureTarget.dimensions(live.frame.size, scale: CGFloat(filter.pointPixelScale))
      name = "窗口 · " + (live.owningApplication?.applicationName ?? "已选择")
      selected = space.global(space.local(live.frame))
    } else if let area {
      selected = space.global(area)
      filter = display.filter
      size = try CaptureTarget.dimensions(area.size, scale: display.scale)
      if action == .recordScreen { name = "全屏 · " + screen.localizedName }
    } else {
      throw ShotError.lost
    }
    let value = CaptureTarget(
      screen: screen, filter: filter, area: area, pixels: size, name: name,
      audioFilter: display.filter)
    let image = try await value.poster()
    target = value
    poster = image
    tool = .watch
    let d = UserDefaults.standard
    let delay = d.object(forKey: "filmDelay") as? Int ?? 3
    options = RecordOptions(
      mic: d.bool(forKey: "filmMic"), system: d.bool(forKey: "filmSound"),
      cursor: !d.bool(forKey: "filmNoCursor"),
      countdown: [0, 3, 5, 10].contains(delay) ? delay : 3,
      fps: d.integer(forKey: "filmRate") == 60 ? 60 : 30)
    phase = .setup
    message = ""
    showSetup(name: name, screen: screen, selected: selected)
  }

  private func showSetup(name: String, screen: NSScreen, selected: CGRect) {
    let visible = screen.visibleFrame
    selectionFrame = RecordingLayout.overlay(selected: selected, screen: screen.frame)
    let frame = RecordingLayout.toolbar(target: selectionFrame, visible: visible)
    let bar = ShotPanel(frame)
    bar.title = "录屏工具栏"
    bar.isMovableByWindowBackground = true
    bar.escape = { [weak self] in
      guard let self else { return }
      if self.tool == .watch { self.dismissSetup() } else { self.chooseShield(.watch) }
    }
    let host = NSHostingView(
      rootView: RecordingSetup(model: self, name: name, compact: frame.width < 730))
    host.sizingOptions = []
    bar.contentView = host
    window = bar
    showSelection()
    NSApp.activate(ignoringOtherApps: true)
    bar.makeKeyAndOrderFront(nil)
  }

  private func showSelection() {
    if selectionFrame != target?.screen.frame {
      let border = ShotPanel(selectionFrame.insetBy(dx: -2, dy: -2))
      border.ignoresMouseEvents = true
      let line = NSView(frame: CGRect(origin: .zero, size: border.frame.size))
      line.wantsLayer = true
      line.layer?.borderWidth = 2
      line.layer?.borderColor = NSColor.controlAccentColor.cgColor
      border.contentView = line
      outline = border
      border.orderFrontRegardless()
    }
    updatePlane()
  }

  func chooseShield(_ mode: ShieldTool) {
    guard phase == .setup else { return }
    tool = tool == mode ? .watch : mode
    message = ""
    updatePlane()
  }

  private func updatePlane() {
    removePlane()
    guard tool != .watch, let poster else { return }
    // Only the mask gesture needs a frozen image. It exactly fills the chosen
    // region, so normalized coordinates never include a toolbar or letterbox.
    let panel = ShotPanel(selectionFrame)
    panel.acceptsKeys = false
    let host = NSHostingView(rootView: RecordingMaskPlane(model: self, poster: poster))
    host.sizingOptions = []
    panel.contentView = host
    panel.escape = { [weak self] in self?.chooseShield(.watch) }
    maskPlane = panel
    panel.orderFrontRegardless()
    window?.orderFrontRegardless()
  }

  private func removePlane() {
    maskPlane?.orderOut(nil)
    maskPlane?.contentView = nil
    maskPlane = nil
  }

  private func show<V: View>(
    _ content: V, title: String, screen: NSScreen, preferred: CGSize, minimum: CGSize
  ) {
    let space = screen.visibleFrame
    let w = MovieWindow(
      contentRect: CGRect(
        origin: .zero,
        size: CGSize(
          width: min(preferred.width, space.width - 30),
          height: min(preferred.height, space.height - 55))),
      styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false
    )
    w.studio = studio
    w.title = title
    w.titlebarAppearsTransparent = true
    w.titleVisibility = .hidden
    w.styleMask.insert(.fullSizeContentView)
    w.titlebarSeparatorStyle = .none
    w.isReleasedWhenClosed = false
    w.delegate = self
    let v = NSHostingView(rootView: content.ignoresSafeArea(.container, edges: .top))
    v.sizingOptions = []
    // An NSHostingView installed as contentView resets window size limits on layout.
    // Let a plain AppKit container own the minimum, even across theme changes.
    let wrapper = NSView(frame: w.contentView!.bounds)
    v.autoresizingMask = [.width, .height]
    v.frame = wrapper.bounds
    wrapper.addSubview(v)
    w.contentView = wrapper
    w.minSize = minimum
    w.setFrameOrigin(CGPoint(x: space.midX - w.frame.width / 2, y: space.midY - w.frame.height / 2))
    w.isRestorable = false
    self.window = w
    NSApp.activate(ignoringOtherApps: true)
    w.makeKeyAndOrderFront(nil)
  }
  func bringForward() {
    if let window, phase == .review || phase == .setup || phase == .authorizing {
      NSApp.activate(ignoringOtherApps: true)
      if window.isMiniaturized { window.deminiaturize(nil) }
      maskPlane?.orderFrontRegardless()
      window.makeKeyAndOrderFront(nil)
    } else {
      control?.orderFrontRegardless()
    }
  }
  func windowShouldClose(_ sender: NSWindow) -> Bool {
    if phase == .review, let studio {
      guard !studio.busy else {
        NSSound.beep()
        return false
      }
      if !studio.saved {
        let alert = NSAlert()
        alert.messageText = "丢弃尚未导出的录屏？"
        alert.informativeText = "关闭会删除本次临时录屏和剪辑，不会影响已导出的文件。"
        alert.addButton(withTitle: "继续编辑")
        alert.addButton(withTitle: "丢弃录屏")
        guard alert.runModal() == .alertSecondButtonReturn else { return false }
      }
    } else if phase != .setup {
      return false
    }
    return true
  }
  func windowWillClose(_ n: Notification) {
    if let w = n.object as? NSWindow, w === window { reset() }
  }
  func reselect(_ action: Action) {
    guard phase == .setup else { return }
    reset()
    owner.begin(action)
  }
  func dismissSetup() { if phase == .setup { reset() } }
  private func reset() {
    launch?.cancel()
    launch = nil
    timer?.invalidate()
    timer = nil
    studio?.close()
    studio = nil
    window?.delegate = nil
    window?.orderOut(nil)
    window?.contentView = nil
    window = nil
    removePlane()
    hideControls()
    phase = .idle
    session = nil
    trackingHold = false
    target = nil
    poster = nil
    elapsed = 0
    received = []
    closing = false
    message = ""
    updateStatus()
  }
  func screenChanged() {
    guard let target, phase != .review else { return }
    guard let live = NSScreen.screens.first(where: { $0 == target.screen }),
      live.frame == target.screen.frame
    else {
      if canPause {
        stopOrShow()
      } else if phase == .starting {
        stopOrShow()
      } else if phase != .finishing {
        reset()
      }
      return
    }
  }
  func start() {
    guard phase == .setup, let target, let poster else { return }
    trackingHold = false
    message = ""
    phase = .authorizing
    launch = Task { [weak self] in
      guard let self else { return }
      if options.mic {
        let access = AVCaptureDevice.authorizationStatus(for: .audio)
        var ok = access == .authorized
        if access == .notDetermined { ok = await AVCaptureDevice.requestAccess(for: .audio) }
        guard !Task.isCancelled else { return }
        if !ok || AVCaptureDevice.default(for: .audio) == nil {
          phase = .setup
          message = "麦克风不可用。请在系统设置中允许访问，或关闭麦克风后重试。"
          bringForward()
          return
        }
      }
      let d = UserDefaults.standard
      d.set(options.system, forKey: "filmSound")
      d.set(options.mic, forKey: "filmMic")
      d.set(!options.cursor, forKey: "filmNoCursor")
      d.set(options.fps, forKey: "filmRate")
      d.set(options.countdown, forKey: "filmDelay")
      remaining = options.countdown
      window?.orderOut(nil)
      removePlane()
      hideControls()
      previousApp?.activate(options: [])
      phase = .countdown
      showControls(target)
      updateStatus()
      do {
        while remaining > 0 {
          try await Task.sleep(for: .seconds(1))
          remaining -= 1
        }
        try Task.checkCancellation()
        phase = .starting
        // Resolve the exclusion after the control panel is on screen.
        let content = try await SCShareableContent.excludingDesktopWindows(
          true, onScreenWindowsOnly: false)
        try Task.checkCancellation()
        let display = try DisplayShot(target.screen, content: content)
        guard
          content.applications.contains(where: {
            $0.processID == ProcessInfo.processInfo.processIdentifier
          })
        else { throw FilmError("无法从画面排除录制控件，请重试。") }
        let capture = CaptureTarget(
          screen: target.screen, filter: target.area == nil ? target.filter : display.filter,
          area: target.area, pixels: target.pixels, name: target.name, audioFilter: display.filter)
        let opts = options
        let sink = try await Task.detached(priority: .userInitiated) {
          try FilmCapture(size: target.pixels, options: opts, reference: poster)
        }.value
        if Task.isCancelled {
          _ = try? await sink.finish(discard: true)
          return
        }
        session = sink
        sink.onInterruption = { [weak self, weak sink] info in
          Task { @MainActor in
            guard let self, let sink, self.session === sink else { return }
            self.message = info
            self.stopOrShow()
          }
        }
        sink.onTrackingHold = { [weak self, weak sink] holding in
          Task { @MainActor in
            guard let self, let sink, self.session === sink else { return }
            self.trackingHold = holding
          }
        }
        sink.onFirstFrame = { [weak self, weak sink] in
          Task { @MainActor in
            guard let self, let sink, self.session === sink, self.phase == .starting, !self.closing
            else { return }
            self.phase = .recording
            self.since = hostSeconds()
            self.updateStatus()
            self.timer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) {
              [weak self] _ in
              Task { @MainActor in
                guard let self, self.phase == .recording else { return }
                self.elapsed = hostSeconds() - self.since
              }
            }
          }
        }
        sink.onAudio = { [weak self, weak sink] kind in
          Task { @MainActor in
            if let self, let sink, self.session === sink { self.received.insert(kind) }
          }
        }
        try await sink.start(target: capture)
        if closing {
          await finish(sink, discard: phase == .starting && message.isEmpty)
          return
        }
        self.poster = nil
        self.window?.delegate = nil
        self.window?.contentView = nil
        self.window = nil
        for _ in 0..<60 {
          if phase != .starting { return }
          try await Task.sleep(for: .milliseconds(100))
        }
        if phase == .starting {
          message = "没有收到画面，请重新选择目标。"
          await finish(sink, discard: false)
        }
      } catch is CancellationError { return } catch {
        guard !Task.isCancelled else { return }
        if let session { _ = try? await session.finish(discard: true) }
        self.session = nil
        hideControls()
        closing = false
        phase = .setup
        showSelection()
        message = error.localizedDescription
        updateStatus()
        bringForward()
      }
    }
  }
  #if DEBUG
    // Exercise the production window chrome using synthetic media, never a live stream.
    func reviewSetup(_ image: CGImage) -> NSWindow? {
      phase = .setup
      options = RecordOptions(mic: true, system: true)
      options.masks = [FilmMask(rect: CGRect(x: 0.075, y: 0.46, width: 0.245, height: 0.092))]
      poster = image
      let screen = owner.currentScreen
      showSetup(name: "区域录屏", screen: screen, selected: screen.frame)
      return window
    }
    func reviewMovie(_ model: StudioModel) -> NSWindow? {
      reset()
      studio = model
      phase = .review
      show(
        StudioView(model: model), title: "录屏剪辑", screen: owner.currentScreen,
        preferred: CGSize(width: 1100, height: 776), minimum: CGSize(width: 856, height: 590))
      return window
    }
    func endReview() { reset() }
  #endif
  private func updateStatus() {
    let symbol =
      canPause || phase == .countdown || phase == .starting
      ? (paused ? "pause.circle.fill" : "record.circle.fill") : "viewfinder"
    owner.item.button?.image = NSImage(
      systemSymbolName: symbol, accessibilityDescription: "Safe Shot")
    owner.item.button?.contentTintColor = symbol == "viewfinder" ? nil : .systemRed
  }
  private func showControls(_ target: CaptureTarget) {
    let visible = target.screen.visibleFrame
    var position = CGPoint(x: visible.midX - 198, y: visible.minY + 18)
    if let area = target.area, area.size != target.screen.frame.size {
      let r = ScreenSpace(
        frame: target.screen.frame, primaryHeight: NSScreen.screens.first!.frame.height
      ).global(area)
      let border = ShotPanel(r.insetBy(dx: -2, dy: -2))
      border.ignoresMouseEvents = true
      let line = NSView(frame: CGRect(origin: .zero, size: border.frame.size))
      line.wantsLayer = true
      line.layer?.borderWidth = 2
      line.layer?.borderColor = brandNS.cgColor
      border.contentView = line
      outline = border
      border.orderFrontRegardless()
      position.x = max(visible.minX, min(r.midX - 198, visible.maxX - 396))
      if r.minY >= visible.minY + 80 {
        position.y = r.minY - 76
      } else if r.maxY < visible.maxY - 80 {
        position.y = r.maxY + 6
      }
    }
    let bar = ShotPanel(CGRect(origin: position, size: CGSize(width: 396, height: 68)))
    bar.styleMask.insert(.nonactivatingPanel)
    bar.isMovableByWindowBackground = true
    let host = NSHostingView(rootView: FilmControls(model: self))
    host.sizingOptions = []
    bar.contentView = host
    control = bar
    bar.orderFrontRegardless()
  }
  private func hideControls() {
    for p in [control, outline] {
      p?.orderOut(nil)
      p?.contentView = nil
    }
    control = nil
    outline = nil
  }
  func togglePause() {
    guard canPause, let session else { return }
    let pause = !paused
    session.pause(pause)
    if pause { elapsed = hostSeconds() - since } else { since = hostSeconds() - elapsed }
    phase = pause ? .paused : .recording
    updateStatus()
  }
  func stopOrShow() {
    if phase == .countdown || (phase == .starting && session == nil) {
      launch?.cancel()
      hideControls()
      phase = .setup
      showSelection()
      updateStatus()
      bringForward()
    } else if (phase == .starting || canPause) && window != nil && session != nil {
      // A frame can arrive before startCapture returns. Let startup finish
      // before stopping its streams, even if the user stopped on frame one.
      closing = true
    } else if phase == .starting, let session {
      phase = .finishing
      launch?.cancel()
      Task { await finish(session, discard: message.isEmpty) }
    } else if canPause, let session {
      phase = .finishing
      Task { await finish(session, discard: false) }
    } else {
      bringForward()
    }
  }
  private func finish(_ sink: FilmCapture, discard: Bool) async {
    phase = .finishing
    timer?.invalidate()
    timer = nil
    updateStatus()
    guard let target else {
      reset()
      return
    }
    do {
      guard let take = try await sink.finish(discard: discard) else {
        reset()
        return
      }
      self.session = nil
      hideControls()
      window?.delegate = nil
      window?.contentView = nil
      window = nil
      let model = try await StudioModel.create(take)
      studio = model
      phase = .review
      show(
        StudioView(model: model), title: "录屏剪辑", screen: target.screen,
        preferred: CGSize(width: 1100, height: 776), minimum: CGSize(width: 856, height: 590))
    } catch {
      reset()
      owner.report(error)
    }
  }
}
