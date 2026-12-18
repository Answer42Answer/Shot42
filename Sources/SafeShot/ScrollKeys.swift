import AppKit
import Carbon.HIToolbox

// Only these unmodified keys are reserved, and only while capturing a long image.
// Carbon routes them even when the document being scrolled is the key window.
enum ScrollKey: UInt32, CaseIterable {
  case escape = 53
  case enter = 36
  case keypadEnter = 76

  init?(event: NSEvent) {
    guard event.type == .keyDown,
      event.modifierFlags.isDisjoint(with: [.command, .control, .option, .shift])
    else { return nil }
    self.init(rawValue: UInt32(event.keyCode))
  }
}

final class ScrollKeys {
  static let signature: OSType = 0x5353_4352
  typealias Release = () -> Void
  typealias Register = (ScrollKey, EventHotKeyID) -> Release?
  // The app enables registration once its Carbon handler is installed.
  var register: Register?
  private var nextID: UInt32 = 0
  private var bindings = [UInt32: (key: ScrollKey, release: Release)]()
  private var action: ((ScrollKey) -> Void)?

  static func reserve(_ key: ScrollKey, id: EventHotKeyID) -> Release? {
    var ref: EventHotKeyRef?
    guard
      RegisterEventHotKey(
        key.rawValue, 0, id, GetApplicationEventTarget(), UInt32(kEventHotKeyExclusive), &ref
      ) == noErr, let ref
    else { return nil }
    return { UnregisterEventHotKey(ref) }
  }

  func start(_ perform: @escaping (ScrollKey) -> Void) -> Bool {
    stop()
    guard let register else { return false }
    action = perform
    for key in ScrollKey.allCases {
      // Never let a queued event from the last capture finish a new one.
      nextID &+= 1
      let id = EventHotKeyID(signature: Self.signature, id: nextID)
      if let release = register(key, id) {
        bindings[id.id] = (key, release)
      }
    }
    return bindings.count == ScrollKey.allCases.count
  }

  func handle(_ id: EventHotKeyID) -> Bool {
    guard id.signature == Self.signature, let key = bindings[id.id]?.key, let action else {
      return false
    }
    action(key)
    return true
  }

  func stop() {
    action = nil
    for binding in bindings.values { binding.release() }
    bindings.removeAll()
  }
  deinit { stop() }
}
