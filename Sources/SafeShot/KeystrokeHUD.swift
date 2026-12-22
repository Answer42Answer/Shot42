import AppKit
import ApplicationServices
import CoreImage
import CoreImage.CIFilterBuiltins
import CoreText
import Foundation
import os

enum KeystrokePosition: String, CaseIterable, Identifiable, Equatable {
  case bottomCenter
  case bottomLeft
  case bottomRight
  case topCenter

  var id: String { rawValue }

  var title: String {
    switch self {
    case .bottomCenter: return tr("下中", "Bot")
    case .bottomLeft: return tr("左下", "BL")
    case .bottomRight: return tr("右下", "BR")
    case .topCenter: return tr("上中", "Top")
    }
  }
}

enum KeystrokeTheme: String, CaseIterable, Identifiable, Equatable {
  case darkGlass
  case lightGlass

  var id: String { rawValue }

  var title: String {
    switch self {
    case .darkGlass: return tr("深色", "Dark")
    case .lightGlass: return tr("浅色", "Light")
    }
  }
}

struct KeystrokeSettings: Equatable {
  var enabled: Bool = true
  var position: KeystrokePosition = .bottomCenter
  var theme: KeystrokeTheme = .darkGlass
  var scale: Double = 1.0
}

enum KeystrokeFormatter {
  static var hasAccessibilityPermission: Bool {
    AXIsProcessTrusted()
  }

  static func openAccessibilitySettings() {
    if let url = URL(
      string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
    {
      NSWorkspace.shared.open(url)
    }
  }

  /// Formats only modifier shortcuts (`⌘`/`⌃`/`⌥` combos) and special keys (`⏎`, `⎋`, `⇥`, `⌫`, arrows, F-keys)
  /// so plain-text password typing is never recorded.
  static func format(_ event: NSEvent) -> String? {
    let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
    let hasPrimaryModifier = !flags.intersection([.command, .control, .option]).isEmpty
    let special = specialKeyName(for: event.keyCode, hasPrimaryModifier: hasPrimaryModifier)

    if !hasPrimaryModifier && special == nil {
      return nil
    }

    var prefix = ""
    if flags.contains(.control) { prefix += "⌃" }
    if flags.contains(.option) { prefix += "⌥" }
    if flags.contains(.shift) { prefix += "⇧" }
    if flags.contains(.command) { prefix += "⌘" }

    let keyText: String
    if let special {
      keyText = special
    } else if let chars = event.charactersIgnoringModifiers?.trimmingCharacters(in: .whitespacesAndNewlines),
      !chars.isEmpty
    {
      keyText = chars.uppercased()
    } else {
      return nil
    }
    return prefix + keyText
  }

  private static func specialKeyName(for keyCode: UInt16, hasPrimaryModifier: Bool) -> String? {
    switch keyCode {
    case 36, 76: return "⏎"
    case 48: return "⇥"
    case 49: return hasPrimaryModifier ? "Space" : nil
    case 51: return "⌫"
    case 53: return "⎋"
    case 117: return "⌦"
    case 123: return "←"
    case 124: return "→"
    case 125: return "↓"
    case 126: return "↑"
    case 122: return "F1"
    case 120: return "F2"
    case 99: return "F3"
    case 118: return "F4"
    case 96: return "F5"
    case 97: return "F6"
    case 98: return "F7"
    case 100: return "F8"
    case 101: return "F9"
    case 109: return "F10"
    case 103: return "F11"
    case 111: return "F12"
    default: return nil
    }
  }
}

/// GPU-friendly macOS keycap pill HUD compositor.
final class KeystrokeCompositor: @unchecked Sendable {
  let settings: KeystrokeSettings
  let events: [KeystrokeEvent]
  private let cacheLock = OSAllocatedUnfairLock(initialState: [String: CIImage]())

  init(events: [KeystrokeEvent], settings: KeystrokeSettings) {
    self.events = events.sorted { $0.t < $1.t }
    self.settings = settings
  }

  func activeKeystroke(at outputTime: Double) -> (label: String, alpha: Double)? {
    guard settings.enabled, !events.isEmpty else { return nil }
    // Binary search for the last event starting at or before `outputTime`.
    var lo = 0
    var hi = events.count
    while lo < hi {
      let mid = (lo + hi) / 2
      if events[mid].t <= outputTime {
        lo = mid + 1
      } else {
        hi = mid
      }
    }
    var active: KeystrokeEvent?
    var i = lo - 1
    while i >= 0 {
      let ev = events[i]
      if outputTime <= ev.endT {
        active = ev
        break
      }
      if outputTime - ev.t > 4.0 { break }
      i -= 1
    }
    guard let ev = active else { return nil }
    let fadeIn = 0.12
    let fadeOut = 0.22
    let inAlpha = min(1.0, max(0.0, (outputTime - ev.t) / fadeIn))
    let outAlpha = min(1.0, max(0.0, (ev.endT - outputTime) / fadeOut))
    let alpha = min(inAlpha, outAlpha)
    return (ev.label, alpha)
  }

  func composite(over canvas: CIImage, at outputTime: Double) -> CIImage {
    guard let (label, alpha) = activeKeystroke(at: outputTime), alpha > 0.01 else {
      return canvas
    }
    let ext = canvas.extent
    guard ext.width > 32, ext.height > 32 else { return canvas }
    guard let pill = pillImage(for: label) else { return canvas }

    let scaleRef = max(0.55, min(ext.width, ext.height) / 900.0) * CGFloat(settings.scale) * 0.65
    var scaled = pill.transformed(by: CGAffineTransform(scaleX: scaleRef, y: scaleRef))
    if alpha < 0.99 {
      scaled = scaled.applyingFilter(
        "CIColorMatrix",
        parameters: ["inputAVector": CIVector(x: 0, y: 0, z: 0, w: CGFloat(alpha))])
    }

    let margin = min(ext.width, ext.height) * 0.055
    let w = scaled.extent.width
    let h = scaled.extent.height
    let x: CGFloat
    let y: CGFloat
    switch settings.position {
    case .bottomCenter:
      x = ext.midX - w / 2
      y = ext.minY + margin
    case .bottomLeft:
      x = ext.minX + margin
      y = ext.minY + margin
    case .bottomRight:
      x = ext.maxX - margin - w
      y = ext.minY + margin
    case .topCenter:
      x = ext.midX - w / 2
      y = ext.maxY - margin - h
    }

    let tx = x - scaled.extent.minX
    let ty = y - scaled.extent.minY
    return scaled
      .transformed(by: CGAffineTransform(translationX: tx, y: ty))
      .composited(over: canvas)
      .cropped(to: ext)
  }

  private func pillImage(for label: String) -> CIImage? {
    let key = "\(settings.theme.rawValue)::\(label)"
    if let cached = cacheLock.withLock({ $0[key] }) {
      return cached
    }
    guard let built = Self.renderPill(label: label, theme: settings.theme) else { return nil }
    cacheLock.withLock { $0[key] = built }
    return built
  }

  private static func renderPill(label: String, theme: KeystrokeTheme) -> CIImage? {
    // Use thread-safe CoreText on AVVideoComposition's background render queue.
    let font = CTFontCreateWithName("HelveticaNeue-Medium" as CFString, 38, nil)
    let textColor =
      theme == .darkGlass
      ? CGColor(red: 1, green: 1, blue: 1, alpha: 1)
      : CGColor(red: 0.10, green: 0.11, blue: 0.14, alpha: 1)
    let attrs: [NSAttributedString.Key: Any] = [
      NSAttributedString.Key(kCTFontAttributeName as String): font,
      NSAttributedString.Key(kCTForegroundColorAttributeName as String): textColor,
    ]
    let attrStr = NSAttributedString(string: label, attributes: attrs)
    let line = CTLineCreateWithAttributedString(attrStr)
    var ascent: CGFloat = 0
    var descent: CGFloat = 0
    var leading: CGFloat = 0
    let textW = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))
    let textH = ascent + descent
    let padX: CGFloat = 28
    let padY: CGFloat = 14
    let shadowPad: CGFloat = 14
    let pillW = ceil(textW + padX * 2)
    let pillH = ceil(textH + padY * 2)
    let width = Int(pillW + shadowPad * 2)
    let height = Int(pillH + shadowPad * 2)
    guard width > 0, height > 0, width <= 2048 else { return nil }

    let cs = CGColorSpaceCreateDeviceRGB()
    guard
      let ctx = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
        space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return nil }

    let pillRect = CGRect(x: shadowPad, y: shadowPad, width: pillW, height: pillH)
    let corner = min(18, pillH / 2)
    let path = CGPath(roundedRect: pillRect, cornerWidth: corner, cornerHeight: corner, transform: nil)

    ctx.saveGState()
    ctx.setShadow(
      offset: CGSize(width: 0, height: -4), blur: 10,
      color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.32))
    ctx.addPath(path)
    if theme == .darkGlass {
      ctx.setFillColor(CGColor(red: 0.10, green: 0.11, blue: 0.15, alpha: 0.86))
    } else {
      ctx.setFillColor(CGColor(red: 0.96, green: 0.97, blue: 0.99, alpha: 0.90))
    }
    ctx.fillPath()
    ctx.restoreGState()

    ctx.addPath(path)
    ctx.setStrokeColor(
      theme == .darkGlass
        ? CGColor(red: 1, green: 1, blue: 1, alpha: 0.22)
        : CGColor(red: 0, green: 0, blue: 0, alpha: 0.14))
    ctx.setLineWidth(2.0)
    ctx.strokePath()

    ctx.textMatrix = .identity
    ctx.textPosition = CGPoint(
      x: shadowPad + (pillW - textW) / 2,
      y: shadowPad + (pillH - textH) / 2 + descent)
    CTLineDraw(line, ctx)

    guard let cg = ctx.makeImage() else { return nil }
    return CIImage(cgImage: cg)
  }
}

/// Velocity-driven directional motion blur for Smart Zoom pans.
/// Leaves static frames completely untouched so UI text stays razor-sharp.
enum MotionBlurCompositor {
  static func apply(
    to image: CIImage, velocityX: Double, velocityY: Double, strength: Double
  ) -> CIImage {
    guard strength > 0.01 else { return image }
    let speed = hypot(velocityX, velocityY)
    guard speed > 0.08 else { return image }
    let radius = min(22.0, speed * 14.0 * strength)
    guard radius >= 0.6 else { return image }

    let ext = image.extent
    let angle = atan2(-velocityY, velocityX)
    let filter = CIFilter.motionBlur()
    filter.inputImage = image.clampedToExtent()
    filter.radius = Float(radius)
    filter.angle = Float(angle)
    return filter.outputImage?.cropped(to: ext) ?? image
  }
}
