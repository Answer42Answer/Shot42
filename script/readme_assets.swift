import AVFoundation
import AppKit
import SwiftUI

@testable import SafeShot

private let output = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)

private func ink(_ hex: Int, _ alpha: CGFloat = 1) -> NSColor {
  NSColor(
    srgbRed: CGFloat(hex >> 16) / 255, green: CGFloat((hex >> 8) & 255) / 255,
    blue: CGFloat(hex & 255) / 255, alpha: alpha)
}
func text(
  _ value: String, _ x: CGFloat, _ y: CGFloat, _ size: CGFloat, _ weight: NSFont.Weight,
  _ color: Int, _ tracking: CGFloat = 0
) {
  (value as NSString).draw(
    at: CGPoint(x: x, y: y),
    withAttributes: [
      .font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: ink(color),
      .kern: tracking,
    ])
}
func gradient(_ c: CGContext, _ colors: [Int], _ from: CGPoint, _ to: CGPoint) {
  let g = CGGradient(
    colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
    colors: colors.map { ink($0).cgColor } as CFArray, locations: nil)!
  c.drawLinearGradient(
    g, start: from, end: to, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
}
func paint(_ w: Int, _ h: Int, _ draw: (CGContext) -> Void) throws -> CGImage {
  let raster = try Raster(2 * w, 2 * h)
  let c = raster.context
  c.translateBy(x: 0, y: CGFloat(2 * h))
  c.scaleBy(x: 2, y: -2)
  NSGraphicsContext.saveGraphicsState()
  NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: true)
  defer { NSGraphicsContext.restoreGraphicsState() }
  draw(c)
  return try raster.image()
}
func glow(
  _ c: CGContext, _ x: CGFloat, _ y: CGFloat, _ radius: CGFloat, _ hex: Int, _ opacity: CGFloat
) {
  let g = CGGradient(
    colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
    colors: [ink(hex, opacity).cgColor, ink(hex, 0).cgColor] as CFArray, locations: nil)!
  c.drawRadialGradient(
    g, startCenter: .init(x: x, y: y), startRadius: 0, endCenter: .init(x: x, y: y),
    endRadius: radius, options: [])
}
func polygon(_ c: CGContext, _ top: [(CGFloat, CGFloat)], _ color: Int, _ alpha: CGFloat = 1) {
  c.addLines(between: top.map { CGPoint(x: $0.0, y: $0.1) })
  c.closePath()
  c.setFillColor(ink(color, alpha).cgColor)
  c.fillPath()
}
// Illustrate a fictional flight, without a real travel document or a scannable code.
func fuji(_ c: CGContext, _ shift: CGFloat = 0) {
  gradient(c, [0x7076de, 0xc4bff5, 0xffd2c1], .init(x: 0, y: 0), .init(x: 0, y: 142))
  glow(c, 124, 72, 74, 0xffdbb7, 0.89)
  c.setFillColor(ink(0xff835f).cgColor)
  c.fillEllipse(in: .init(x: 113 + shift, y: 39, width: 47, height: 47))
  for (x, y, w) in [(-20, 42, 75), (20, 45, 68), (142, 64, 72), (120, 68, 44), (-12, 104, 91)] {
    c.setFillColor(ink(0xfff1eb, 0.65).cgColor)
    c.fillEllipse(in: .init(x: CGFloat(x) - shift, y: CGFloat(y), width: CGFloat(w), height: 2))
  }
  polygon(
    c,
    [
      (-12, 133), (39, 105), (63, 88), (83, 69), (98, 69), (121, 94), (146, 114), (221, 142),
      (218, 196), (-12, 195),
    ], 0x3c4e9a)
  polygon(
    c,
    [
      (89, 71), (98, 69), (121, 94), (146, 114), (221, 142), (160, 150), (128, 124), (137, 140),
      (114, 122), (103, 97), (100, 110),
    ], 0x8775bc)
  polygon(
    c,
    [
      (83, 69), (98, 69), (111, 84), (124, 96), (111, 90), (115, 98), (98, 84), (102, 93), (94, 84),
      (93, 96), (88, 85), (76, 102), (80, 90), (66, 101), (75, 86), (52, 98), (64, 87),
    ], 0xfff2f4)
  polygon(c, [(95, 69), (98, 69), (111, 84), (124, 96), (111, 90), (115, 98), (98, 84)], 0xffd0c7)
  polygon(c, [(-14, 141), (70, 101), (45, 123), (68, 111), (51, 138), (0, 172)], 0x6072c6)
  for j in 0..<3 {
    var points = [(CGFloat, CGFloat)]()
    for i in -10...100 {
      let x = Double(2 * i)
      let y =
        124.0 + 14 * Double(j) + 10 * sin(x / 46 + Double(j) * 3.0) + 1.4 * sin(x / 6) + 0.65
        * cos(x * 3)
      points.append((x, y))
    }
    polygon(c, points + [(200, 166), (-20, 166)], [0x6766b3, 0x414793, 0x292d70][j])
  }
  c.saveGState()
  c.clip(to: .init(x: -20, y: 165, width: 230, height: 90))
  gradient(c, [0xfbd1c5, 0x9494e6, 0x6064cf], .init(x: 0, y: 164), .init(x: 0, y: 225))
  for i in 0..<42 {
    let a = CGFloat(i)
    c.setFillColor(ink(0xfff8ec, 0.5).cgColor)
    c.fill(
      CGRect(
        x: 126 + sin(a * 3) * 24 + shift, y: 165 + a * 1.4, width: 21 + cos(a) * 14, height: 0.65))
  }
  c.restoreGState()
  for x in stride(from: -4, through: 198, by: 4) {
    let h = CGFloat(63 - abs((x + 206) % 105 - 32) / 5) + sin(CGFloat(x) * 1.8) * 13
    if x > 50 && x < 162 { continue }
    let base: CGFloat = x < 50 ? 207 + CGFloat(x) * 0.65 : 231 - CGFloat(x - 162) * 0.7
    for j in 0..<5 {
      let cx = CGFloat(x)
      let y = base - h * 0.68 + CGFloat(j) * 6
      let half = CGFloat(j) * 0.65 + 2.6
      polygon(c, [(cx, y), (cx - half, y + 13), (cx + half, y + 13)], 0x1a1f52)
    }
  }
  polygon(
    c,
    [(-20, 195), (38, 206), (52, 220), (100, 236), (152, 218), (202, 180), (204, 260), (-20, 260)],
    0x1a1f52)
}
let ticket = CGRect(x: 510, y: 75, width: 550, height: 232)
func pass(_ c: CGContext, shift: CGFloat = 0) {
  c.saveGState()
  defer { c.restoreGState() }
  c.setFillColor(ink(0xfefeff).cgColor)
  c.fill(.init(x: 0, y: 0, width: 550, height: 232))
  c.saveGState()
  c.translateBy(x: 360, y: 0)
  c.clip(to: .init(x: 0, y: 0, width: 190, height: 232))
  fuji(c, shift)
  c.restoreGState()
  let iris = 0x6046d9
  let black = 0x191936
  let muted = 0x64647f
  text("NORTHWIND", 24, 18, 14, .heavy, iris, 0.85)
  text("BOARDING PASS", 218, 20, 11, .semibold, muted, 0.6)
  text("HGH", 22, 50, 46, .bold, black, -1.3)
  text("NRT", 241, 50, 46, .bold, black, -1.3)
  text("Hangzhou", 26, 104, 15, .medium, muted)
  text("Tokyo", 292, 104, 15, .medium, muted)
  c.setStrokeColor(ink(iris, 0.55).cgColor)
  c.setLineDash(phase: 0, lengths: [3, 3])
  c.setLineWidth(1.3)
  for (a, b) in [(139, 161), (202, 228)] {
    c.move(to: .init(x: a, y: 80))
    c.addLine(to: .init(x: b, y: 80))
    c.strokePath()
  }
  text("✈︎", 166, 61, 29, .medium, iris)
  c.setStrokeColor(ink(0xd3d1e5).cgColor)
  c.setLineWidth(1)
  c.move(to: .init(x: 0, y: 145))
  c.addLine(to: .init(x: 360, y: 145))
  c.strokePath()
  text("PASSENGER", 26, 161, 11, .semibold, muted, 0.6)
  text("ALEX LIN", 26, 182, 20, .bold, black)
  text("FLIGHT", 198, 161, 11, .semibold, muted, 0.6)
  text("NW 042", 198, 182, 20, .bold, black)
  text("SEAT", 297, 161, 11, .semibold, muted, 0.6)
  text("14A", 297, 182, 20, .bold, black)
}

// NSView.cacheDisplay skips the system compositor, dropping the glass behind
// the toolbar. Let WindowServer render only our own synthetic view, underneath
// the wallpaper. Never activate, accept input or fall back to a display capture.
@MainActor final class DemoWindow: NSWindow {
  override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
    frameRect
  }
  override var canBecomeKey: Bool { false }
  override var canBecomeMain: Bool { false }
}
@MainActor func snap(_ v: NSView, _ name: String, dark: Bool = false, studio: Bool = false)
  async throws
{
  let app = NSApplication.shared
  guard let area = NSScreen.screens.first?.frame else { throw ShotError.lost }
  let frame = CGRect(
    x: area.midX - v.bounds.width / 2, y: area.midY - v.bounds.height / 2, width: v.bounds.width,
    height: v.bounds.height)
  let w = DemoWindow(
    contentRect: frame,
    styleMask: studio
      ? [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView] : [.borderless],
    backing: .buffered, defer: false)
  w.titlebarSeparatorStyle = .none
  w.titlebarAppearsTransparent = true
  w.titleVisibility = .hidden
  w.ignoresMouseEvents = true
  w.isReleasedWhenClosed = false
  w.animationBehavior = .none
  w.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
  w.backgroundColor = .clear
  w.isOpaque = false
  w.contentView = v
  w.level = .init(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) - 1)
  w.setFrame(frame, display: false)
  precondition(
    w.level.rawValue < Int(CGWindowLevelForKey(.desktopWindow))
      && app.activationPolicy() == .prohibited)
  w.order(.below, relativeTo: 0)
  defer { w.orderOut(nil) }
  v.layoutSubtreeIfNeeded()
  w.displayIfNeeded()
  try await Task.sleep(for: .milliseconds(620))
  print("Rendering", name, "at", w.backingScaleFactor, "×")
  precondition(
    w.isVisible && w.windowNumber > 0 && w.level.rawValue < Int(CGWindowLevelForKey(.desktopWindow))
  )
  let p = Process()
  p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
  p.arguments = [
    "-x", "-o", "-l", String(w.windowNumber), output.appendingPathComponent(name + ".png").path,
  ]
  try p.run()
  p.waitUntilExit()
  guard p.terminationStatus == 0 else { throw ShotError.render }
}

func sky(_ c: CGContext) {
  gradient(c, [0x161634, 0x35277a, 0x8271ff, 0xa5ccff], .init(x: 0, y: 0), .init(x: 1120, y: 460))
  glow(c, 910, 110, 610, 0x937dff, 0.82)
  glow(c, 480, 475, 370, 0x387dff, 0.74)
  for i in 0..<2 {
    c.saveGState()
    let y = CGFloat(i) * 112
    let path = CGMutablePath()
    path.move(to: .init(x: -5, y: 348 + y))
    path.addCurve(
      to: .init(x: 1125, y: 54 + y), control1: .init(x: 463, y: 651 + y),
      control2: .init(x: 763, y: 22 + y))
    path.addLine(to: .init(x: 1125, y: 485))
    path.addLine(to: .init(x: -5, y: 485))
    path.closeSubpath()
    c.addPath(path)
    c.clip()
    gradient(
      c, i == 0 ? [0x473fd8, 0x9589ff, 0xf0e7ff] : [0x212251, 0x4d46be, 0x9991ff],
      .init(x: 610, y: 511), .init(x: 518, y: 291))
    glow(c, 969, 233, 420, 0x9eafff, 0.6)
    for j in 1..<38 {
      let q = CGFloat(j) * 4.5
      c.move(to: .init(x: -5, y: 348 + y + q))
      c.addCurve(
        to: .init(x: 1125, y: 54 + y + q * 1.65), control1: .init(x: 463, y: 651 + y + q * 0.85),
        control2: .init(x: 763, y: 22 + y + q * 1.65))
      c.setStrokeColor(ink(0xffffff, 0.22 - 0.005 * CGFloat(j)).cgColor)
      c.setLineWidth(0.7)
      c.strokePath()
    }
    c.restoreGState()
  }
}
@MainActor final class Branding: NSView {
  var zh = false
  override var isFlipped: Bool { true }
  override func draw(_ dirtyRect: NSRect) {
    let icon = NSImage(contentsOfFile: "Resources/Shot42.iconset/icon_256x256.png")!
    icon.draw(
      in: .init(x: 45, y: 110, width: 104, height: 104), from: .zero, operation: .sourceOver,
      fraction: 1, respectFlipped: true, hints: nil)
    text("Shot42", 157, 114, 77, .bold, 0xffffff, -3.2)
    if zh {
      text("随心截取，", 57, 233, 32, .semibold, 0xffffff)
      text("只分享你想分享的。", 57, 278, 32, .semibold, 0xc8c3ff)
    } else {
      text("Capture your screen.", 57, 235, 31, .semibold, 0xffffff, -0.6)
      text("Share only what you choose.", 57, 276, 31, .semibold, 0xd3ceff, -0.6)
    }
  }
}
@MainActor func cover() async throws {
  let background = try paint(1120, 464) { c in
    sky(c)
    c.translateBy(x: ticket.minX, y: ticket.minY)
    c.setShadow(offset: CGSize(width: 0, height: 16), blur: 34, color: ink(0x101044, 0.57).cgColor)
    c.setFillColor(ink(0xffffff).cgColor)
    c.fill(.init(origin: .zero, size: ticket.size))
    c.setShadow(offset: .zero, blur: 0, color: nil)
    pass(c)
  }
  for zh in [false, true] {
    let c = CanvasView(background, scale: 2)
    c.crop = ticket
    c.controls.tool = .mask
    var mark = Mark(
      tool: .mask, points: [.init(x: 539, y: 261), .init(x: 663, y: 280)], width: 3,
      color: .systemRed)
    mark.mask = Mask(mode: .pixel, step: 13, pad: 4, light: false, seed: 917, palette: .surround)
    c.commit(mark)
    c.presentSelection()
    let brand = Branding(frame: c.bounds)
    brand.zh = zh
    c.addSubview(brand)
    try await snap(c, zh ? "cover-zh" : "cover-en")
  }
}

// Send synthetic frames straight to the encoder. No display, app window, audio
// stream or microphone is opened as a recording source.
@MainActor func makeClip() async throws -> FilmTake {
  let box = CGRect(x: 90.0 / 680, y: 245.0 / 360, width: 132.0 / 680, height: 28.0 / 360)
  let settings = RecordOptions(masks: [FilmMask(rect: box)])
  let film = try FilmCapture(
    size: .init(width: 1360, height: 720), options: settings, reference: nil)
  let ctx = CIContext(options: [.cacheIntermediates: false])
  let start = hostSeconds()
  for i in 0..<36 {
    let t = CGFloat(i) / 35
    let image = try paint(680, 360) { c in
      gradient(c, [0x8586ed, 0xebeaff, 0xb4acf3], .init(x: 0, y: 0), .init(x: 640, y: 372))
      glow(c, 180 + t * 380, 250, 300, 0x846dff, 0.76)
      c.translateBy(x: 65, y: 64)
      c.setShadow(offset: .init(width: 0, height: 12), blur: 28, color: ink(0x201059, 0.4).cgColor)
      let path = CGPath(
        roundedRect: .init(x: 0, y: 0, width: 550, height: 232), cornerWidth: 13, cornerHeight: 13,
        transform: nil)
      c.addPath(path)
      c.setFillColor(ink(0xffffff).cgColor)
      c.fillPath()
      c.setShadow(offset: .zero, blur: 0, color: nil)
      c.addPath(path)
      c.clip()
      pass(c, shift: 12 * (t - 0.5))
    }
    var buffer: CVPixelBuffer?
    guard
      CVPixelBufferCreate(
        nil, 1360, 720, kCVPixelFormatType_32BGRA,
        [kCVPixelBufferIOSurfacePropertiesKey as String: [:]] as CFDictionary, &buffer)
        == kCVReturnSuccess, let buffer
    else { throw ShotError.render }
    ctx.render(CIImage(cgImage: image), to: buffer)
    try film.push(buffer, hostTime: start + Double(i) / 4)
    try await Task.sleep(for: .milliseconds(15))
  }
  guard let take = try await film.finish(now: start + 9) else { throw ShotError.render }
  return take
}
@MainActor func studioShots() async throws {
  let take = try await makeClip()
  let model = try await StudioModel.create(take)
  defer { model.close() }
  model.lower = 1.2
  model.upper = 7.6
  model.seek(3.8)
  for _ in 0..<80 where model.thumbnails.isEmpty { try await Task.sleep(for: .milliseconds(50)) }
  guard !model.thumbnails.isEmpty else { throw ShotError.render }
  let wrapper = NSView(frame: CGRect(x: 0, y: 0, width: 904, height: 642))
  let view = NSHostingView(
    rootView: StudioView(model: model).ignoresSafeArea(.container, edges: .top).environment(
      \.controlActiveState, .key))
  view.sizingOptions = []
  view.autoresizingMask = [.width, .height]
  view.frame = wrapper.bounds
  wrapper.addSubview(view)
  try await snap(wrapper, "studio", dark: true, studio: true)
}

func samples() throws {
  let modeWidth = 280
  let gap = 20
  let height = 92
  let sheet = try Raster((modeWidth + gap) * Mode.allCases.count - gap, height)
  for (i, mode) in Mode.allCases.enumerated() {
    let box = CGRect(x: i * (modeWidth + gap), y: 0, width: modeWidth, height: height)
    try sheet.cover(box, Mask(mode: mode, step: 18, pad: 0, light: true, seed: 342, palette: .iris))
  }
  try Raster.png(sheet.image()).write(to: output.appendingPathComponent("textures.png"))
}

@main struct ExportSamples {
  @MainActor static func main() async throws {
    guard CommandLine.arguments.count == 2 else { throw ShotError.render }
    let app = NSApplication.shared
    app.setActivationPolicy(.prohibited)
    try samples()
    try await cover()
    try await studioShots()
  }
}
