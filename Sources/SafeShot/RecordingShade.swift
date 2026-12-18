import AppKit
import ScreenCaptureKit

// This layer only describes what to highlight on the desktop. The recording filter,
// crop and masking coordinates remain owned by CaptureTarget.
@MainActor final class RecordingShade {
  private(set) var panels: [ShotPanel] = []
  private(set) var frame: CGRect?
  private var timer: Timer?
  private let screens: @MainActor () -> [CGRect]
  private let present: @MainActor (ShotPanel) -> Void

  init(
    screens: @escaping @MainActor () -> [CGRect] = { NSScreen.screens.map { $0.frame } },
    present: @escaping @MainActor (ShotPanel) -> Void = { $0.orderFrontRegardless() }
  ) {
    self.screens = screens
    self.present = present
  }

  // Only window recording follows a moving subject. Region recording remains anchored
  // to the display even as windows inside the region move.
  func show(_ selected: CGRect, follow: (() -> CGRect?)? = nil) {
    timer?.invalidate()
    timer = nil
    guard let follow else {
      update(selected)
      return
    }
    update(follow())
    let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] timer in
      MainActor.assumeIsolated {
        guard let self else {
          timer.invalidate()
          return
        }
        let next = follow()
        if next != self.frame { self.update(next) }
      }
    }
    RunLoop.main.add(timer, forMode: .common)
    self.timer = timer
  }

  func stop() {
    timer?.invalidate()
    timer = nil
    update(nil)
  }

  private func update(_ selected: CGRect?) {
    frame = selected
    // A spanning window needs one opening per intersected display. A fully
    // recorded display and unrelated displays need no overlay at all.
    let displays = screens().filter { screen in
      guard let selected else { return false }
      return screen.intersects(selected) && !selected.contains(screen)
    }
    panels.removeAll { panel in
      guard !displays.contains(panel.frame) else { return false }
      panel.orderOut(nil)
      return true
    }
    guard let selected else { return }
    for screen in displays {
      // Preserve the full rectangle, including off-screen edges, so the border
      // never crosses the picture along a display seam.
      let opening = CGRect(
        x: selected.minX - screen.minX, y: screen.maxY - selected.maxY,
        width: selected.width, height: selected.height)
      if let panel = panels.first(where: { $0.frame == screen }) {
        (panel.contentView as? CaptureShade)?.opening = opening
      } else {
        let panel = CaptureShade.panel(screen: screen, opening: opening)
        panels.append(panel)
        present(panel)
      }
    }
  }

  // Read just this window's geometry. A temporary disappearance only clears
  // the desktop shading, never changes the capture source or stops the stream.
  static func liveFrame(of window: SCWindow) -> CGRect? {
    guard let primary = NSScreen.screens.first,
      let owner = window.owningApplication?.processID,
      let list = CGWindowListCopyWindowInfo(.optionIncludingWindow, window.windowID)
        as? [[String: Any]], let info = list.first,
      info[kCGWindowNumber as String] as? CGWindowID == window.windowID,
      info[kCGWindowOwnerPID as String] as? pid_t == owner,
      info[kCGWindowIsOnscreen as String] as? Bool != false,
      let bounds = info[kCGWindowBounds as String] as? [String: Any],
      let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary),
      !rect.isEmpty, !rect.isInfinite
    else { return nil }
    return ScreenSpace(frame: primary.frame, primaryHeight: primary.frame.height).global(rect)
  }
}
