import AppKit
import CoreGraphics
import SwiftUI

enum PermissionPane {
  case screenRecording
  case microphone

  var settingsURL: URL {
    switch self {
    case .screenRecording:
      URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!
    case .microphone:
      URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!
    }
  }

  @MainActor static func open(_ pane: PermissionPane) {
    NSWorkspace.shared.open(pane.settingsURL)
  }

  @MainActor static func systemSettingsWindowFrame() -> CGRect? {
    guard
      let app = NSRunningApplication.runningApplications(
        withBundleIdentifier: "com.apple.systempreferences"
      ).first,
      let primaryHeight = NSScreen.screens.first?.frame.maxY,
      let list = CGWindowListCopyWindowInfo(
        [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID
      ) as? [[String: Any]]
    else { return nil }
    let pid = app.processIdentifier
    var best: CGRect?
    for info in list {
      guard (info[kCGWindowOwnerPID as String] as? pid_t) == pid,
        (info[kCGWindowLayer as String] as? Int) == 0,
        let boundsDict = info[kCGWindowBounds as String] as? [String: Any],
        let cgBounds = CGRect(dictionaryRepresentation: boundsDict as CFDictionary),
        cgBounds.width >= 400, cgBounds.height >= 300
      else { continue }
      let appKitFrame = CGRect(
        x: cgBounds.minX,
        y: primaryHeight - cgBounds.maxY,
        width: cgBounds.width,
        height: cgBounds.height)
      if let current = best {
        if appKitFrame.width * appKitFrame.height > current.width * current.height {
          best = appKitFrame
        }
      } else {
        best = appKitFrame
      }
    }
    return best
  }
}

enum PermissionGuidePlacement {
  static let panelSize = CGSize(width: 472, height: 196)

  static func panelFrame(
    size: CGSize = panelSize, visibleFrame: CGRect, settingsFrame: CGRect?
  ) -> CGRect {
    let margin: CGFloat = 18
    let gap: CGFloat = 14
    let minX = visibleFrame.minX + margin
    let maxX = max(minX, visibleFrame.maxX - margin - size.width)
    func clampedX(_ targetMidX: CGFloat) -> CGFloat {
      min(maxX, max(minX, targetMidX - size.width / 2))
    }

    func makeRect(x: CGFloat, y: CGFloat) -> CGRect {
      CGRect(x: x.rounded(), y: y.rounded(), width: size.width, height: size.height)
    }

    if let settings = settingsFrame, settings.intersects(visibleFrame) {
      let belowY = settings.minY - size.height - gap
      if belowY >= visibleFrame.minY + margin {
        return makeRect(x: clampedX(settings.midX), y: belowY)
      }
      let aboveY = settings.maxY + gap
      if aboveY + size.height <= visibleFrame.maxY - margin {
        return makeRect(x: clampedX(settings.midX), y: aboveY)
      }
      return makeRect(x: clampedX(settings.midX), y: visibleFrame.minY + 24)
    }

    return makeRect(x: clampedX(visibleFrame.midX), y: visibleFrame.minY + 48)
  }
}

@MainActor
final class PermissionGuideModel: ObservableObject {
  @Published var granted: Bool
  @Published var isDragging = false
  @Published var didDropExternally = false
  let appURL: URL
  private let checkAccess: () -> Bool
  private let openSettingsAction: @MainActor () -> Void
  private let relaunchAction: @MainActor () -> Void
  var onClose: () -> Void = {}
  var onGranted: () -> Void = {}

  init(
    appURL: URL = Bundle.main.bundleURL,
    checkAccess: @escaping () -> Bool = CGPreflightScreenCaptureAccess,
    openSettings: @escaping @MainActor () -> Void = { PermissionPane.open(.screenRecording) },
    relaunch: @escaping @MainActor () -> Void = PermissionGuideController.relaunchCurrentApp
  ) {
    self.appURL = appURL
    self.checkAccess = checkAccess
    self.openSettingsAction = openSettings
    self.relaunchAction = relaunch
    self.granted = checkAccess()
  }

  func refresh() {
    let wasGranted = granted
    let nowGranted = checkAccess()
    granted = nowGranted
    if !wasGranted && nowGranted {
      onGranted()
    }
  }

  func openSettings() {
    openSettingsAction()
  }

  func relaunch() {
    relaunchAction()
  }

  func handleDragEnded(operation: NSDragOperation) {
    isDragging = false
    if !operation.isEmpty {
      didDropExternally = true
      refresh()
    }
  }
}

final class DraggableAppView: NSView, NSDraggingSource {
  var appURL: URL
  var onHoverChanged: (Bool) -> Void
  var onDraggingChanged: (Bool) -> Void
  var onDragEnded: (NSDragOperation) -> Void

  private var mouseDownLocation: CGPoint?
  private var dragStarted = false
  private var cursorPushed = false
  private var trackingAreaRef: NSTrackingArea?

  init(
    appURL: URL,
    onHoverChanged: @escaping (Bool) -> Void = { _ in },
    onDraggingChanged: @escaping (Bool) -> Void = { _ in },
    onDragEnded: @escaping (NSDragOperation) -> Void = { _ in }
  ) {
    self.appURL = appURL
    self.onHoverChanged = onHoverChanged
    self.onDraggingChanged = onDraggingChanged
    self.onDragEnded = onDragEnded
    super.init(frame: .zero)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  override var mouseDownCanMoveWindow: Bool { false }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let trackingAreaRef { removeTrackingArea(trackingAreaRef) }
    let area = NSTrackingArea(
      rect: bounds,
      options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
      owner: self, userInfo: nil)
    addTrackingArea(area)
    trackingAreaRef = area
  }

  override func resetCursorRects() {
    super.resetCursorRects()
    addCursorRect(bounds, cursor: .openHand)
  }

  override func mouseEntered(with event: NSEvent) {
    onHoverChanged(true)
  }

  override func mouseExited(with event: NSEvent) {
    onHoverChanged(false)
  }

  override func mouseDown(with event: NSEvent) {
    mouseDownLocation = convert(event.locationInWindow, from: nil)
    dragStarted = false
    pushClosedHand()
  }

  override func mouseDragged(with event: NSEvent) {
    guard !dragStarted, let start = mouseDownLocation else { return }
    let current = convert(event.locationInWindow, from: nil)
    guard hypot(current.x - start.x, current.y - start.y) >= 3 else { return }
    dragStarted = true

    let item = NSDraggingItem(pasteboardWriter: appURL as NSURL)
    let iconSize: CGFloat = 64
    let preview = Self.dragPreviewImage(for: appURL, size: iconSize)
    let frame = CGRect(
      x: current.x - iconSize / 2,
      y: current.y - iconSize / 2,
      width: iconSize,
      height: iconSize)
    item.setDraggingFrame(frame, contents: preview)
    onDraggingChanged(true)
    beginDraggingSession(with: [item], event: event, source: self)
  }

  override func mouseUp(with event: NSEvent) {
    mouseDownLocation = nil
    if !dragStarted { popClosedHand() }
  }

  func sourceOperationMask(for context: NSDraggingContext) -> NSDragOperation {
    .copy
  }

  func draggingSession(
    _ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext
  ) -> NSDragOperation {
    sourceOperationMask(for: context)
  }

  func draggingSession(
    _ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation
  ) {
    mouseDownLocation = nil
    dragStarted = false
    popClosedHand()
    onDragEnded(operation)
  }

  private func pushClosedHand() {
    guard !cursorPushed else { return }
    NSCursor.closedHand.push()
    cursorPushed = true
  }

  private func popClosedHand() {
    guard cursorPushed else { return }
    NSCursor.pop()
    cursorPushed = false
  }

  private static func dragPreviewImage(for url: URL, size: CGFloat) -> NSImage {
    let base: NSImage
    if let icon = NSApp?.applicationIconImage, icon.size.width > 0 {
      base = icon
    } else {
      base = NSWorkspace.shared.icon(forFile: url.path)
    }
    let result = NSImage(size: CGSize(width: size, height: size))
    result.lockFocus()
    base.draw(in: CGRect(origin: .zero, size: CGSize(width: size, height: size)))
    result.unlockFocus()
    return result
  }
}

private struct DraggableAppOverlay: NSViewRepresentable {
  let appURL: URL
  let onHoverChanged: (Bool) -> Void
  let onDraggingChanged: (Bool) -> Void
  let onDragEnded: (NSDragOperation) -> Void

  func makeNSView(context: Context) -> DraggableAppView {
    DraggableAppView(
      appURL: appURL,
      onHoverChanged: onHoverChanged,
      onDraggingChanged: onDraggingChanged,
      onDragEnded: onDragEnded)
  }

  func updateNSView(_ nsView: DraggableAppView, context: Context) {
    nsView.appURL = appURL
    nsView.onHoverChanged = onHoverChanged
    nsView.onDraggingChanged = onDraggingChanged
    nsView.onDragEnded = onDragEnded
  }
}

private struct DraggableAppTile: View {
  @ObservedObject var model: PermissionGuideModel
  @State private var hovered = false
  @Environment(\.accessibilityReduceMotion) private var reduce

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
    ZStack {
      shape
        .fill(hovered ? iris.opacity(0.11) : Color.primary.opacity(0.055))
        .overlay(
          shape.strokeBorder(
            model.isDragging ? iris.opacity(0.85) : (hovered ? iris.opacity(0.55) : .primary.opacity(0.14)),
            style: StrokeStyle(
              lineWidth: model.isDragging || hovered ? 1.5 : 1,
              dash: model.isDragging ? [5, 3] : []))
        )
      VStack(spacing: 5) {
        Image(nsImage: NSApp.applicationIconImage)
          .resizable()
          .scaledToFit()
          .frame(width: 46, height: 46)
          .shadow(color: .black.opacity(0.18), radius: 5, y: 2)
          .opacity(model.isDragging ? 0.35 : 1)
          .scaleEffect(hovered && !model.isDragging && !reduce ? 1.06 : 1)
        Text(model.appURL.lastPathComponent)
          .font(.system(size: 11, weight: .semibold))
          .lineLimit(1)
        HStack(spacing: 3) {
          Image(systemName: "hand.point.up.left.fill")
            .font(.system(size: 9))
          Text(model.isDragging ? tr("拖向设置", "Dragging…") : tr("按住拖动", "Drag me"))
            .font(.system(size: 10, weight: .medium))
        }
        .foregroundStyle(hovered || model.isDragging ? irisInk : .secondary)
      }
      .padding(.horizontal, 8)
      .padding(.vertical, 8)
      .animation(reduce ? nil : .easeOut(duration: 0.14), value: hovered)
      .animation(reduce ? nil : .easeOut(duration: 0.14), value: model.isDragging)

      DraggableAppOverlay(
        appURL: model.appURL,
        onHoverChanged: { hovered = $0 },
        onDraggingChanged: { model.isDragging = $0 },
        onDragEnded: { model.handleDragEnded(operation: $0) })
    }
    .frame(width: 116, height: 96)
    .help(tr("将 Shot42.app 拖入系统设置的「录屏与系统录音」列表", "Drag Shot42.app into Screen & System Audio Recording in System Settings"))
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(tr("可拖动的 Shot42.app 图标", "Draggable Shot42.app icon"))
    .accessibilityHint(tr("拖入系统设置中的录屏与系统录音列表以授权", "Drag into System Settings Screen & System Audio Recording to grant access"))
  }
}

private struct PointerCursorShape: Shape {
  func path(in rect: CGRect) -> Path {
    let sx = rect.width / 16
    let sy = rect.height / 20
    var p = Path()
    p.move(to: CGPoint(x: 1 * sx, y: 1 * sy))
    p.addLine(to: CGPoint(x: 1 * sx, y: 15.5 * sy))
    p.addLine(to: CGPoint(x: 4.9 * sx, y: 12.1 * sy))
    p.addLine(to: CGPoint(x: 7.4 * sx, y: 17.6 * sy))
    p.addLine(to: CGPoint(x: 9.7 * sx, y: 16.6 * sy))
    p.addLine(to: CGPoint(x: 7.2 * sx, y: 11.1 * sy))
    p.addLine(to: CGPoint(x: 12.2 * sx, y: 11.1 * sy))
    p.closeSubpath()
    return p
  }
}

struct DragGuideAnimation: View {
  let isDragging: Bool
  @Environment(\.accessibilityReduceMotion) private var reduce

  var body: some View {
    TimelineView(.animation(paused: reduce || isDragging)) { context in
      let phase = phaseValue(at: context.date)
      let travel = easeInOutCubic(min(1, max(0, (phase - 0.14) / 0.48)))
      let pressing = phase >= 0.08 && phase <= 0.68
      let dropped = !isDragging && (reduce || (phase >= 0.60 && phase <= 0.90))
      let cursorOpacity: Double = isDragging ? 0 : (phase > 0.88 ? max(0, (1 - phase) / 0.12) : 1)
      let ghostOpacity: Double = isDragging ? 0 : (phase >= 0.10 && phase < 0.64 ? 1 : (phase >= 0.64 && phase < 0.72 ? Double((0.72 - phase) / 0.08) : 0))

      ZStack(alignment: .leading) {
        // Curved dashed guide path connecting the real draggable tile to the drop target.
        Canvas { ctx, size in
          var curve = Path()
          curve.move(to: CGPoint(x: 8, y: 50))
          curve.addQuadCurve(
            to: CGPoint(x: size.width - 134, y: 46),
            control: CGPoint(x: (size.width - 126) / 2, y: 14))
          ctx.stroke(
            curve,
            with: .color(isDragging ? iris.opacity(0.75) : .secondary.opacity(0.38)),
            style: StrokeStyle(lineWidth: 1.5, lineCap: .round, dash: [4, 4]))
          var arrow = Path()
          let end = CGPoint(x: size.width - 133, y: 46)
          arrow.move(to: CGPoint(x: end.x - 6, y: end.y - 5))
          arrow.addLine(to: end)
          arrow.addLine(to: CGPoint(x: end.x - 7, y: end.y + 3))
          ctx.stroke(
            arrow,
            with: .color(isDragging ? iris.opacity(0.85) : .secondary.opacity(0.48)),
            style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
        }

        // Stylized mini System Settings drop target card on the right.
        HStack {
          Spacer(minLength: 0)
          dropTargetCard(highlighted: isDragging || dropped)
        }

        // Animated ghost icon + macOS pointer gliding along the arc.
        if !reduce && !isDragging {
          let point = arcPoint(t: travel)
          ZStack(alignment: .topLeading) {
            if ghostOpacity > 0.01 {
              ZStack(alignment: .topTrailing) {
                Image(nsImage: NSApp.applicationIconImage)
                  .resizable()
                  .scaledToFit()
                  .frame(width: 24, height: 24)
                  .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                  .shadow(color: .black.opacity(0.24), radius: 4, y: 2)
                if travel > 0.72 {
                  Image(systemName: "plus.circle.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(.white, .green)
                    .offset(x: 4, y: -4)
                }
              }
              .offset(x: -12, y: -12)
              .opacity(ghostOpacity)
            }
            PointerCursorShape()
              .fill(.black)
              .overlay(PointerCursorShape().stroke(.white, lineWidth: 1.25))
              .frame(width: 15, height: 19)
              .shadow(color: .black.opacity(0.32), radius: 2.5, y: 1)
              .scaleEffect(pressing ? 0.90 : 1.0, anchor: .topLeading)
              .offset(x: 1, y: 2)
              .opacity(cursorOpacity)
          }
          .position(point)
          .allowsHitTesting(false)
        } else if reduce && !isDragging {
          Image(systemName: "plus.circle.fill")
            .font(.system(size: 16))
            .foregroundStyle(.white, .green)
            .position(x: 162, y: 38)
            .allowsHitTesting(false)
        }
      }
      .frame(maxWidth: .infinity)
      .frame(height: 96)
    }
  }

  private func dropTargetCard(highlighted: Bool) -> some View {
    let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
    return VStack(alignment: .leading, spacing: 6) {
      HStack(spacing: 5) {
        Image(systemName: "display")
          .font(.system(size: 10, weight: .semibold))
          .foregroundStyle(highlighted ? irisInk : .secondary)
        Text(isDragging ? tr("松手添加", "Drop here") : tr("录屏与系统录音", "Screen Recording"))
          .font(.system(size: 10, weight: .semibold))
          .lineLimit(1)
        Spacer(minLength: 0)
      }
      VStack(spacing: 4) {
        miniRow(active: false)
        miniRow(active: highlighted)
      }
    }
    .padding(9)
    .frame(width: 146, height: 82)
    .background(
      shape.fill(highlighted ? (isDragging ? iris.opacity(0.14) : Color.green.opacity(0.10)) : Color.primary.opacity(0.045))
    )
    .overlay(
      shape.strokeBorder(
        highlighted ? (isDragging ? iris : Color.green.opacity(0.7)) : Color.primary.opacity(0.14),
        style: StrokeStyle(lineWidth: highlighted ? 1.5 : 1, dash: isDragging ? [4, 3] : []))
    )
    .animation(reduce ? nil : .easeOut(duration: 0.16), value: highlighted)
  }

  private func miniRow(active: Bool) -> some View {
    HStack(spacing: 6) {
      RoundedRectangle(cornerRadius: 4, style: .continuous)
        .fill(active ? iris.opacity(0.85) : Color.secondary.opacity(0.22))
        .frame(width: 16, height: 16)
        .overlay {
          if active {
            Image(systemName: "viewfinder")
              .font(.system(size: 8, weight: .bold))
              .foregroundStyle(.white)
          }
        }
      RoundedRectangle(cornerRadius: 3)
        .fill(active ? Color.primary.opacity(0.45) : Color.secondary.opacity(0.20))
        .frame(width: active ? 52 : 62, height: 6)
      Spacer(minLength: 0)
      Capsule()
        .fill(active ? Color.green : Color.secondary.opacity(0.24))
        .frame(width: 18, height: 10)
        .overlay(alignment: active ? .trailing : .leading) {
          Circle().fill(.white).frame(width: 8, height: 8).padding(1)
        }
    }
    .padding(.horizontal, 6)
    .padding(.vertical, 4)
    .background(
      RoundedRectangle(cornerRadius: 7, style: .continuous)
        .fill(active ? Color.primary.opacity(0.06) : Color.clear)
    )
  }

  private func phaseValue(at date: Date) -> Double {
    if reduce { return 0.72 }
    let period = 2.4
    return date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: period) / period
  }

  private func easeInOutCubic(_ t: Double) -> Double {
    t < 0.5 ? 4 * t * t * t : 1 - pow(-2 * t + 2, 3) / 2
  }

  private func arcPoint(t: Double) -> CGPoint {
    // Matches the visual space across the 294pt animation track (from left edge near the tile into the right card).
    let start = CGPoint(x: 16, y: 50)
    let control = CGPoint(x: 120, y: 12)
    let end = CGPoint(x: 224, y: 54)
    let u = 1 - t
    let x = u * u * start.x + 2 * u * t * control.x + t * t * end.x
    let y = u * u * start.y + 2 * u * t * control.y + t * t * end.y
    return CGPoint(x: x, y: y)
  }
}

struct PermissionGuideView: View {
  @ObservedObject var model: PermissionGuideModel

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack(spacing: 8) {
        Image(systemName: model.granted ? "checkmark.circle.fill" : "hand.draw")
          .font(.system(size: 14, weight: .semibold))
          .foregroundStyle(model.granted ? Color.green : irisInk)
        Text(
          model.granted
            ? tr("已获得屏幕录制权限", "Screen Recording Access Granted")
            : tr("拖入系统设置即可完成授权", "Drag Shot42 into System Settings")
        )
        .font(.system(size: 14, weight: .semibold))
        Spacer(minLength: 0)
        Button {
          model.onClose()
        } label: {
          Image(systemName: "xmark.circle.fill")
            .font(.system(size: 15))
            .foregroundStyle(.secondary)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(tr("关闭", "Close"))
      }

      if model.granted {
        HStack(spacing: 12) {
          Text(tr("现在可以直接使用截图、长截图和录屏功能。", "You can now capture screenshots, scroll captures, and screen recordings."))
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
          Spacer(minLength: 8)
          Button(tr("完成", "Done")) {
            model.onClose()
          }
          .mainAction(.green)
          .controlSize(.small)
        }
        .padding(.vertical, 12)
      } else {
        HStack(spacing: 14) {
          DraggableAppTile(model: model)
          DragGuideAnimation(isDragging: model.isDragging)
        }

        HStack(spacing: 8) {
          Text(
            model.didDropExternally
              ? tr("若系统设置未提示重启，请点右侧重启使权限立即生效。", "If macOS didn't prompt to reopen, click Reopen to apply access.")
              : tr("直接拖进上方「录屏与系统录音」列表，无需点「+」查找。", "Drop into Screen & System Audio Recording above—no + picker needed.")
          )
          .font(.caption)
          .foregroundStyle(.secondary)
          .lineLimit(2)
          .fixedSize(horizontal: false, vertical: true)
          Spacer(minLength: 6)
          Button(tr("打开设置", "Open Settings")) {
            model.openSettings()
          }
          .controlSize(.small)
          if model.didDropExternally {
            Button(tr("重启生效", "Reopen")) {
              model.relaunch()
            }
            .mainAction()
            .controlSize(.small)
          } else {
            Button(tr("重启生效", "Reopen")) {
              model.relaunch()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
          }
        }
      }
    }
    .padding(.horizontal, 18)
    .padding(.vertical, 15)
    .frame(width: PermissionGuidePlacement.panelSize.width)
    .shotGlass(22)
  }
}

@MainActor
final class PermissionGuideController {
  static let permissionChangedNotification = Notification.Name("Shot42PermissionChanged")

  private var panel: NSPanel?
  private var model: PermissionGuideModel?
  private var pollTimer: Timer?
  private var repositionWork: DispatchWorkItem?
  private var dismissWork: DispatchWorkItem?
  private var moveObserver: NSObjectProtocol?
  private var isProgrammaticMove = false
  private var userMoved = false

  func show(on screen: NSScreen, openSettings: Bool = true) {
    if openSettings {
      PermissionPane.open(.screenRecording)
    }
    if let panel, let model {
      model.refresh()
      if !userMoved {
        let frame = PermissionGuidePlacement.panelFrame(
          size: panel.frame.size,
          visibleFrame: screen.visibleFrame,
          settingsFrame: PermissionPane.systemSettingsWindowFrame())
        movePanel(panel, to: frame)
      }
      panel.orderFrontRegardless()
      scheduleReposition(on: screen)
      startPolling()
      return
    }

    let model = PermissionGuideModel()
    model.onClose = { [weak self] in self?.dismiss() }
    model.onGranted = { [weak self] in
      NotificationCenter.default.post(name: Self.permissionChangedNotification, object: nil)
      self?.pollTimer?.invalidate()
      self?.pollTimer = nil
      self?.scheduleAutoDismiss()
    }
    self.model = model
    self.userMoved = false

    let panel = NSPanel(
      contentRect: CGRect(origin: .zero, size: PermissionGuidePlacement.panelSize),
      styleMask: [.borderless, .nonactivatingPanel],
      backing: .buffered, defer: false)
    panel.level = .floating
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = true
    panel.hidesOnDeactivate = false
    panel.isMovableByWindowBackground = true
    panel.isReleasedWhenClosed = false
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

    let hosting = NSHostingView(rootView: PermissionGuideView(model: model))
    hosting.layoutSubtreeIfNeeded()
    let fitting = hosting.fittingSize
    let targetSize = CGSize(
      width: PermissionGuidePlacement.panelSize.width,
      height: max(150, fitting.height))
    panel.contentView = hosting
    let frame = PermissionGuidePlacement.panelFrame(
      size: targetSize,
      visibleFrame: screen.visibleFrame,
      settingsFrame: PermissionPane.systemSettingsWindowFrame())
    movePanel(panel, to: frame)

    moveObserver = NotificationCenter.default.addObserver(
      forName: NSWindow.didMoveNotification, object: panel, queue: .main
    ) { [weak self] _ in
      Task { @MainActor in
        guard let self, !self.isProgrammaticMove else { return }
        self.userMoved = true
      }
    }

    self.panel = panel
    panel.orderFrontRegardless()
    scheduleReposition(on: screen)
    startPolling()
  }

  func dismiss() {
    pollTimer?.invalidate()
    pollTimer = nil
    repositionWork?.cancel()
    repositionWork = nil
    dismissWork?.cancel()
    dismissWork = nil
    if let moveObserver {
      NotificationCenter.default.removeObserver(moveObserver)
      self.moveObserver = nil
    }
    panel?.orderOut(nil)
    panel?.close()
    panel = nil
    model = nil
    userMoved = false
  }

  private func movePanel(_ panel: NSPanel, to frame: CGRect) {
    isProgrammaticMove = true
    panel.setFrame(frame, display: true)
    isProgrammaticMove = false
  }

  private func scheduleReposition(on screen: NSScreen) {
    repositionWork?.cancel()
    let work = DispatchWorkItem { [weak self] in
      Task { @MainActor in
        guard let self, let panel = self.panel, !self.userMoved else { return }
        let frame = PermissionGuidePlacement.panelFrame(
          size: panel.frame.size,
          visibleFrame: screen.visibleFrame,
          settingsFrame: PermissionPane.systemSettingsWindowFrame())
        self.movePanel(panel, to: frame)
      }
    }
    repositionWork = work
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.55, execute: work)
  }

  private func startPolling() {
    guard model?.granted == false else { return }
    pollTimer?.invalidate()
    pollTimer = Timer.scheduledTimer(withTimeInterval: 0.6, repeats: true) { [weak self] _ in
      Task { @MainActor in
        self?.model?.refresh()
      }
    }
  }

  private func scheduleAutoDismiss() {
    dismissWork?.cancel()
    let work = DispatchWorkItem { [weak self] in
      Task { @MainActor in
        self?.dismiss()
      }
    }
    dismissWork = work
    DispatchQueue.main.asyncAfter(deadline: .now() + 1.8, execute: work)
  }

  static func relaunchCurrentApp() {
    let path = Bundle.main.bundleURL.path
    let task = Process()
    task.executableURL = URL(fileURLWithPath: "/bin/sh")
    task.arguments = ["-c", "sleep 0.35; /usr/bin/open -n \"$1\"", "_", path]
    try? task.run()
    NSApp.terminate(nil)
  }
}
