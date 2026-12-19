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
  @Published private(set) var countdownEscape = false
  private var nextOptions: RecordOptions?
  @Published var received = Set<SoundSource>()
  @Published var elapsed = 0.0
  @Published var message = ""
  @Published private(set) var trackingHold = false
  @Published private(set) var target: CaptureTarget?
  @Published private(set) var adjusting = false
  @Published private(set) var loadingMask = false
  @Published var drawingMask = false
  private var maskRequest: Task<Void, Never>?
  private var regionPanel: ShotPanel?
  private var targetDisplay: CaptureDisplay?
  private var flippedBar = false
  private var region: CanvasView? { regionPanel?.contentView as? CanvasView }
  var canAdjust: Bool {
    phase == .setup && regionPanel != nil && tool == .watch && options.masks.isEmpty
  }
  var needsMask: Bool {
    tool != .watch && !options.masks.contains { $0.follows == (tool == .follow) }
  }
  var canStart: Bool {
    phase == .setup && target != nil && !adjusting && !loadingMask && !drawingMask
      && !needsMask && (options.masks.isEmpty || poster != nil)
  }
  private(set) var poster: CGImage?
  private var window: NSWindow?
  private var control: ShotPanel?
  private let shade: RecordingShade
  private let defaults: UserDefaults
  var maskSource: (CaptureTarget) async throws -> CGImage = { try await $0.maskPoster() }
  private var followedWindow: SCWindow?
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
    case .review: return tr("显示录屏编辑器", "Show Video Editor")
    case .setup, .authorizing: return tr("显示录屏设置", "Show Recording Options")
    case .countdown: return tr("取消倒计时", "Cancel Countdown")
    case .finishing: return tr("正在整理视频…", "Finishing video…")
    case .starting: return tr("取消启动", "Cancel Start")
    default: return tr("停止录制", "Stop Recording")
    }
  }
  init(owner: SafeShotApp, shade: RecordingShade? = nil, defaults: UserDefaults = .standard) {
    self.defaults = defaults
    self.owner = owner
    self.shade = shade ?? RecordingShade()
  }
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
    nextOptions = nil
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
      name = tr("窗口 · ", "Window · ") + (live.owningApplication?.applicationName ?? tr("已选择", "Selected"))
      selected = space.global(space.local(live.frame))
    } else if let area {
      selected = space.global(area)
      filter = display.filter
      size = try CaptureTarget.dimensions(area.size, scale: display.scale)
      if action == .recordScreen { name = tr("全屏 · ", "Display · ") + screen.localizedName }
    } else {
      throw ShotError.lost
    }
    let value = CaptureTarget(
      screen: screen, filter: filter, area: area, pixels: size, name: name,
      audioFilter: display.filter)
    followedWindow = source
    beginSetup(value, selected: selected)
  }

  // Keep the native selection panel and its original drag/resize handling.
  // Region changes only update geometry. Acquire pixels for masks on demand.
  func prepareRegion(
    _ area: CGRect, on screen: NSScreen, filter: SCContentFilter,
    canvas: CanvasView, panel: ShotPanel
  ) {
    guard let pixels = try? CaptureTarget.dimensions(area.size, scale: canvas.scale) else {
      panel.orderOut(nil)
      owner.feedback(tr("录制范围太小，请重新框选", "Recording area too small. Select a larger one."))
      return
    }
    regionPanel = panel
    panel.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue - 1)
    canvas.recordingSize = pixels
    canvas.recordRegion = { [weak self] rect in self?.commitRegion(rect) }
    canvas.adjustingRecording = { [weak self] dragging in
      guard let self, self.canAdjust else { return }
      self.adjusting = dragging
      if dragging {
        self.window?.orderOut(nil)
      } else {
        self.placeToolbar()
        if let bar = self.window as? ShotPanel { self.owner.presentShot(bar, .editor) }
      }
    }
    canvas.output = { [weak self] _ in self?.dismissSetup() }
    panel.setupKey = { [weak self] in self?.setupKey($0) ?? false }
    panel.escape = { [weak self] in self?.dismissSetup() }
    let value = CaptureTarget(
      screen: screen, filter: filter, area: area, pixels: pixels, name: Action.recordArea.title,
      audioFilter: filter)
    beginSetup(value, selected: panel.convertToScreen(canvas.convert(area, to: nil)))
  }

  private func commitRegion(_ rect: CGRect) {
    guard canAdjust, let current = target, let canvas = region, let panel = regionPanel,
      let pixels = try? CaptureTarget.dimensions(rect.size, scale: canvas.scale)
    else { return }
    selectionFrame = panel.convertToScreen(canvas.convert(rect, to: nil))
    target = CaptureTarget(
      screen: current.screen, filter: current.filter, area: rect, pixels: pixels,
      name: current.name, audioFilter: current.audioFilter)
    canvas.recordingSize = pixels
    poster = nil
    message = ""
    if !adjusting { placeToolbar() }
  }

  private func beginSetup(_ value: CaptureTarget, selected: CGRect) {
    target = value
    targetDisplay = CaptureDisplay(value.screen)
    poster = nil
    tool = .watch
    let d = defaults
    let delay = d.object(forKey: "filmDelay") as? Int ?? 3
    options =
      nextOptions
      ?? RecordOptions(
        mic: d.bool(forKey: "filmMic"), system: d.bool(forKey: "filmSound"),
        cursor: !d.bool(forKey: "filmNoCursor"),
        countdown: [0, 3, 5, 10].contains(delay) ? delay : 3,
        fps: d.integer(forKey: "filmRate") == 60 ? 60 : 30)
    nextOptions = nil
    phase = .setup
    message = ""
    showSetup(name: value.name, screen: value.screen, selected: selected)
  }

  private func showSetup(name: String, screen: NSScreen, selected: CGRect) {
    let visible = screen.visibleFrame
    selectionFrame = RecordingLayout.overlay(selected: selected, screen: screen.frame)
    let frame = RecordingLayout.toolbar(target: selectionFrame, visible: visible)
    let bar = ShotPanel(frame)
    bar.title = tr("录屏工具栏", "Recording toolbar")
    bar.isMovableByWindowBackground = false
    bar.setupKey = { [weak self] in self?.setupKey($0) ?? false }
    bar.escape = { [weak self] in self?.escapeSetup() }
    let host = RecordingHost(
      rootView: RecordingSetup(model: self, name: name, compact: frame.width < 730))
    host.sizingOptions = []
    bar.contentView = host
    window = bar
    updatePlane()
    owner.presentShot(bar, .editor)
  }

  private func placeToolbar() {
    guard let target, let window else { return }
    window.setFrame(
      RecordingLayout.toolbar(
        target: selectionFrame, visible: target.screen.visibleFrame, flipped: flippedBar),
      display: false)
  }

  private func escapeSetup() {
    if tool == .watch { dismissSetup() } else { chooseShield(.watch) }
  }

  private func setupKey(_ event: NSEvent) -> Bool {
    guard phase == .setup, event.modifierFlags.intersection([.option, .control]).isEmpty else {
      return false
    }
    if event.modifierFlags.contains(.command) {
      guard event.charactersIgnoringModifiers?.lowercased() == "z",
        !event.modifierFlags.contains(.shift)
      else { return false }
      if !adjusting && !drawingMask { undoMask() }
      return true
    }
    switch event.keyCode {
    case 53: if !event.isARepeat { escapeSetup() }
    case 36, 76: if !event.isARepeat && canStart { start() }
    case 48:
      if !event.isARepeat {
        flippedBar.toggle()
        placeToolbar()
      }
    case 123...126 where canAdjust:
      region?.nudgeRecording(key: event.keyCode, large: event.modifierFlags.contains(.shift))
    default: return false
    }
    return true
  }

  private func showLiveSelection() {
    if let followedWindow {
      shade.show(selectionFrame) { RecordingShade.liveFrame(of: followedWindow) }
    } else {
      shade.show(selectionFrame)
    }
  }

  func chooseShield(_ mode: ShieldTool) {
    guard phase == .setup, !adjusting else { return }
    maskRequest?.cancel()
    maskRequest = nil
    loadingMask = false
    drawingMask = false
    tool = tool == mode ? .watch : mode
    message = ""
    if tool == .watch && options.masks.isEmpty { poster = nil }
    guard tool != .watch, poster == nil, let target else {
      updatePlane()
      return
    }
    loadingMask = true
    regionPanel?.orderOut(nil)
    showLiveSelection()
    maskRequest = Task { [weak self, maskSource] in
      do {
        try Task.checkCancellation()
        let image = try await maskSource(target)
        guard let self, !Task.isCancelled, self.phase == .setup else { return }
        self.poster = image
        self.loadingMask = false
        self.updatePlane()
      } catch {
        guard let self, !Task.isCancelled else { return }
        self.loadingMask = false
        self.message = tr("未能获取打码画面，按 Esc 返回后可重试。", "Could not load a frame for masking. Press Esc and try again.")
        self.updatePlane()
      }
    }
  }

  func undoMask() {
    guard phase == .setup, !drawingMask, !options.masks.isEmpty else { return }
    options.masks.removeLast()
    if options.masks.isEmpty { chooseShield(.watch) }
  }

  private func updatePlane() {
    removePlane()
    if canAdjust, let regionPanel {
      shade.stop()
      regionPanel.ignoresMouseEvents = false
      region?.needsDisplay = true
      if !regionPanel.isVisible { owner.presentShot(regionPanel, .passive) }
      return
    }
    regionPanel?.orderOut(nil)
    guard tool != .watch, let poster else {
      showLiveSelection()
      return
    }
    // While drawing masks, the opening must fit the frozen poster, even for
    // windows that are partly off screen. Resume following on return to live.
    shade.show(selectionFrame)
    // Only the mask gesture needs a frozen image. It exactly fills the chosen
    // region, so normalized coordinates never include a toolbar or letterbox.
    let panel = ShotPanel(selectionFrame)
    panel.acceptsKeys = false
    let host = RecordingHost(rootView: RecordingMaskPlane(model: self, poster: poster))
    host.sizingOptions = []
    panel.contentView = host
    panel.escape = { [weak self] in self?.chooseShield(.watch) }
    maskPlane = panel
    owner.presentShot(panel, .passive)
    if let bar = window as? ShotPanel { owner.presentShot(bar, .editor) }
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
    if let bar = window as? ShotPanel, phase == .setup || phase == .authorizing {
      if let maskPlane { owner.presentShot(maskPlane, .passive) }
      owner.presentShot(bar, .editor)
    } else if let window, phase == .review {
      NSApp.activate(ignoringOtherApps: true)
      if window.isMiniaturized { window.deminiaturize(nil) }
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
        alert.messageText = tr("丢弃尚未导出的录屏？", "Discard unexported recording?")
        alert.informativeText = tr("关闭会删除本次临时录屏和剪辑，不会影响已导出的文件。", "Closing deletes this temporary recording and edits. Exported files are kept.")
        alert.addButton(withTitle: tr("继续编辑", "Keep Editing"))
        alert.addButton(withTitle: tr("丢弃录屏", "Discard Recording"))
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
    guard phase == .setup, !adjusting, !loadingMask, options.masks.isEmpty else { return }
    let kept = options
    let app = previousApp
    reset()
    owner.begin(action)
    // begin() clears stale options synchronously. Carry settings into this
    // re-selection only, never into a later, unrelated capture.
    nextOptions = kept
    previousApp = app
  }
  func dismissSetup() {
    guard phase == .setup else { return }
    let app = previousApp
    reset()
    NSCursor.arrow.set()
    if NSApp.isActive { app?.activate(options: []) }
  }
  private func releaseRegion() {
    regionPanel?.orderOut(nil)
    regionPanel?.contentView = nil
    regionPanel = nil
    adjusting = false
    flippedBar = false
  }
  private func endCountdownKeys() {
    if countdownEscape { owner.keys.scrollKeys.stop() }
    countdownEscape = false
  }
  private func reset() {
    endCountdownKeys()
    maskRequest?.cancel()
    maskRequest = nil
    loadingMask = false
    drawingMask = false
    releaseRegion()
    previousApp = nil
    nextOptions = nil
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
    shade.stop()
    followedWindow = nil
    phase = .idle
    session = nil
    trackingHold = false
    target = nil
    targetDisplay = nil
    poster = nil
    elapsed = 0
    received = []
    closing = false
    message = ""
    updateStatus()
  }
  func screenChanged() {
    guard let targetDisplay, phase != .review else { return }
    guard targetDisplay.isCurrent else {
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
    guard canStart, let target else { return }
    let poster = self.poster
    trackingHold = false
    message = ""
    phase = .authorizing
    regionPanel?.ignoresMouseEvents = true
    launch = Task { [weak self] in
      guard let self, !Task.isCancelled else { return }
      if options.mic {
        let access = AVCaptureDevice.authorizationStatus(for: .audio)
        var ok = access == .authorized
        if access == .notDetermined { ok = await AVCaptureDevice.requestAccess(for: .audio) }
        guard !Task.isCancelled else { return }
        if !ok || AVCaptureDevice.default(for: .audio) == nil {
          phase = .setup
          regionPanel?.ignoresMouseEvents = false
          message = tr("麦克风不可用。请在系统设置中允许访问，或关闭麦克风后重试。", "Microphone unavailable. Allow access in System Settings or turn the microphone off.")
          bringForward()
          return
        }
      }
      let d = defaults
      d.set(options.system, forKey: "filmSound")
      d.set(options.mic, forKey: "filmMic")
      d.set(!options.cursor, forKey: "filmNoCursor")
      d.set(options.fps, forKey: "filmRate")
      d.set(options.countdown, forKey: "filmDelay")
      remaining = options.countdown
      window?.orderOut(nil)
      regionPanel?.orderOut(nil)
      removePlane()
      NSCursor.arrow.set()
      previousApp?.activate(options: [])
      phase = .countdown
      if remaining > 0 {
        countdownEscape = owner.keys.scrollKeys.start(keys: [.escape]) { [weak self] _ in
          guard let self, self.phase == .countdown else { return }
          self.stopOrShow()
        }
      }
      showControls(target)
      updateStatus()
      do {
        while remaining > 0 {
          try await Task.sleep(for: .seconds(1))
          remaining -= 1
        }
        try Task.checkCancellation()
        endCountdownKeys()
        phase = .starting
        let capture = try await target.excludingControls()
        try Task.checkCancellation()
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
        self.releaseRegion()
        self.window?.delegate = nil
        self.window?.contentView = nil
        self.window = nil
        for _ in 0..<60 {
          if phase != .starting { return }
          try await Task.sleep(for: .milliseconds(100))
        }
        if phase == .starting {
          message = tr("没有收到画面，请重新选择目标。", "No frames received. Select the target again.")
          await finish(sink, discard: false)
        }
      } catch is CancellationError { return } catch {
        guard !Task.isCancelled else { return }
        if let session { _ = try? await session.finish(discard: true) }
        self.session = nil
        hideControls()
        closing = false
        phase = .setup
        updatePlane()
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
      showSetup(name: tr("区域录屏", "Record Area"), screen: screen, selected: screen.frame)
      return window
    }
    func reviewMovie(_ model: StudioModel) -> NSWindow? {
      reset()
      studio = model
      phase = .review
      show(
        StudioView(model: model), title: tr("录屏剪辑", "Video Editor"), screen: owner.currentScreen,
        preferred: CGSize(width: 1100, height: 776), minimum: CGSize(width: 856, height: 590))
      return window
    }
    func endReview() { reset() }
  #endif
  private func updateStatus() {
    guard let button = owner.item?.button else { return }
    let active = canPause || phase == .countdown || phase == .starting
    if active {
      button.image = NSImage(
        systemSymbolName: paused ? "pause.circle.fill" : "record.circle.fill",
        accessibilityDescription: paused ? tr("Shot42 已暂停录制", "Shot42 Recording Paused") : tr("Shot42 录屏", "Shot42 Recording"))
    } else {
      button.image = ShotBrand.menuIcon
    }
    button.contentTintColor = active ? .systemRed : nil
  }
  private func showControls(_ target: CaptureTarget) {
    showLiveSelection()
    let visible = target.screen.visibleFrame
    var position = CGPoint(x: visible.midX - 198, y: visible.minY + 18)
    let r = shade.frame ?? selectionFrame
    if r.intersects(visible), !r.contains(visible) {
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
    let host = RecordingHost(rootView: FilmControls(model: self))
    host.sizingOptions = []
    bar.contentView = host
    control = bar
    owner.presentShot(bar, .passive)
  }
  private func hideControls() {
    control?.orderOut(nil)
    control?.contentView = nil
    control = nil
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
      endCountdownKeys()
      hideControls()
      phase = .setup
      updatePlane()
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
    shade.stop()
    followedWindow = nil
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
        StudioView(model: model), title: tr("录屏剪辑", "Video Editor"), screen: target.screen,
        preferred: CGSize(width: 1100, height: 776), minimum: CGSize(width: 856, height: 590))
    } catch {
      reset()
      owner.report(error)
    }
  }
}
