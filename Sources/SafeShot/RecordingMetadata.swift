import AppKit
import Foundation

enum RecordedCursorKind: String, Codable, Equatable, Hashable {
  case arrow
  case pointingHand
  case iBeam
  case crosshair

  static func fromCurrentSystem() -> RecordedCursorKind {
    let current = NSCursor.currentSystem
    if current == NSCursor.pointingHand { return .pointingHand }
    if current == NSCursor.iBeam || current == NSCursor.iBeamCursorForVerticalLayout { return .iBeam }
    if current == NSCursor.crosshair { return .crosshair }
    return .arrow
  }
}

struct CursorSample: Codable, Equatable {
  /// Recording-clock timestamp in seconds.
  var t: Double
  /// Normalized top-left coordinates `[0, 1]` inside the captured frame.
  var x: Double
  var y: Double
  var kind: RecordedCursorKind
}

enum ClickButton: String, Codable, Equatable {
  case left
  case right
  case other
}

struct ClickEvent: Codable, Equatable {
  var t: Double
  var releaseT: Double?
  var x: Double
  var y: Double
  var button: ClickButton
}

struct KeystrokeEvent: Identifiable, Codable, Equatable {
  var id: UUID = UUID()
  var t: Double
  var endT: Double
  var label: String
}

struct RecordingEvents: Codable, Equatable {
  var version: Int = 1
  var samples: [CursorSample] = []
  var clicks: [ClickEvent] = []
  var keystrokes: [KeystrokeEvent] = []

  var isEmpty: Bool { samples.isEmpty && clicks.isEmpty && keystrokes.isEmpty }

  func save(to url: URL) throws {
    let data = try JSONEncoder().encode(self)
    try data.write(to: url, options: .atomic)
  }

  static func load(from url: URL) throws -> RecordingEvents {
    let data = try Data(contentsOf: url)
    return try JSONDecoder().decode(RecordingEvents.self, from: data)
  }
}

/// Captures cursor motion and mouse clicks during recording using global AppKit
/// mouse monitors + a 60Hz sampler (requires zero Accessibility/Input Monitoring TCC).
@MainActor final class LiveEventRecorder {
  private let captureRectProvider: () -> CGRect
  private let timestampProvider: () -> Double?
  private let captureKeys: Bool
  private var monitors: [Any] = []
  private var timer: Timer?
  private var samples: [CursorSample] = []
  private var clicks: [ClickEvent] = []
  private var keystrokes: [KeystrokeEvent] = []
  private var openClickIndices: [ClickButton: Int] = [:]
  private var lastSampledPoint: CGPoint?
  private var lastSampledTime: Double = -1

  init(
    captureRect: @escaping () -> CGRect,
    timestamp: @escaping () -> Double?,
    captureKeys: Bool = false
  ) {
    self.captureRectProvider = captureRect
    self.timestampProvider = timestamp
    self.captureKeys = captureKeys
  }

  deinit {
    nonisolated(unsafe) let staleTimer = timer
    nonisolated(unsafe) let staleMonitors = monitors
    if staleTimer != nil || !staleMonitors.isEmpty {
      DispatchQueue.main.async {
        staleTimer?.invalidate()
        for m in staleMonitors { NSEvent.removeMonitor(m) }
      }
    }
  }

  func start() {
    stopMonitors()
    samples.removeAll(keepingCapacity: true)
    clicks.removeAll(keepingCapacity: true)
    keystrokes.removeAll(keepingCapacity: true)
    openClickIndices.removeAll()
    lastSampledPoint = nil
    lastSampledTime = -1

    // Only listen to discrete clicks & drags in the global monitor; the 60Hz timer
    // handles continuous cursor motion cleanly without 1000Hz MainActor task storms!
    var mask: NSEvent.EventTypeMask = [
      .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp,
    ]
    if captureKeys && KeystrokeFormatter.hasAccessibilityPermission {
      mask.insert(.keyDown)
    }
    if let global = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] event in
      Task { @MainActor in self?.handle(event) }
    }) {
      monitors.append(global)
    }
    if let local = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { [weak self] event in
      self?.handle(event)
      return event
    }) {
      monitors.append(local)
    }

    timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
      Task { @MainActor in self?.pollCursor() }
    }
    if let timer { RunLoop.main.add(timer, forMode: .common) }
  }

  func finish() -> RecordingEvents {
    stopMonitors()
    return RecordingEvents(version: 1, samples: samples, clicks: clicks, keystrokes: keystrokes)
  }

  private func stopMonitors() {
    timer?.invalidate()
    timer = nil
    for m in monitors { NSEvent.removeMonitor(m) }
    monitors.removeAll()
  }

  private func normalizedPoint(_ screenPoint: CGPoint) -> CGPoint? {
    let rect = captureRectProvider()
    guard rect.width > 1, rect.height > 1 else { return nil }
    let nx = (screenPoint.x - rect.minX) / rect.width
    let ny = 1.0 - (screenPoint.y - rect.minY) / rect.height
    return CGPoint(x: nx, y: ny)
  }

  private func pollCursor() {
    guard let t = timestampProvider(), t >= 0 else { return }
    let loc = NSEvent.mouseLocation
    guard let pt = normalizedPoint(loc) else { return }
    // Keep cursor samples when inside or just outside the capture frame
    guard pt.x >= -0.15 && pt.x <= 1.15 && pt.y >= -0.15 && pt.y <= 1.15 else { return }
    if let last = lastSampledPoint, abs(pt.x - last.x) < 0.0004 && abs(pt.y - last.y) < 0.0004,
      t - lastSampledTime < 0.12
    {
      return
    }
    recordSample(t: t, pt: pt)
  }

  private func recordSample(t: Double, pt: CGPoint) {
    let clampedT = max(lastSampledTime, t)
    samples.append(
      CursorSample(t: clampedT, x: pt.x, y: pt.y, kind: RecordedCursorKind.fromCurrentSystem()))
    lastSampledPoint = pt
    lastSampledTime = clampedT
  }

  private func handle(_ event: NSEvent) {
    guard let t = timestampProvider(), t >= 0 else { return }
    let loc = NSEvent.mouseLocation
    guard let pt = normalizedPoint(loc) else { return }
    switch event.type {
    case .mouseMoved, .leftMouseDragged, .rightMouseDragged:
      if pt.x >= -0.15 && pt.x <= 1.15 && pt.y >= -0.15 && pt.y <= 1.15 {
        recordSample(t: t, pt: pt)
      }
    case .leftMouseDown, .rightMouseDown:
      guard pt.x >= 0 && pt.x <= 1 && pt.y >= 0 && pt.y <= 1 else { return }
      recordSample(t: t, pt: pt)
      let button: ClickButton = event.type == .leftMouseDown ? .left : .right
      openClickIndices[button] = clicks.count
      clicks.append(ClickEvent(t: t, releaseT: nil, x: pt.x, y: pt.y, button: button))
    case .leftMouseUp, .rightMouseUp:
      let button: ClickButton = event.type == .leftMouseUp ? .left : .right
      if let idx = openClickIndices.removeValue(forKey: button), clicks.indices.contains(idx) {
        clicks[idx].releaseT = max(clicks[idx].t + 0.04, t)
      }
    case .keyDown:
      guard captureKeys, !event.isARepeat, let label = KeystrokeFormatter.format(event) else { return }
      if let lastIdx = keystrokes.indices.last,
        keystrokes[lastIdx].label == label,
        t - keystrokes[lastIdx].t < 0.75
      {
        keystrokes[lastIdx].endT = max(keystrokes[lastIdx].endT, t + 1.1)
      } else {
        keystrokes.append(KeystrokeEvent(t: t, endT: t + 1.25, label: label))
      }
    default:
      break
    }
  }
}
