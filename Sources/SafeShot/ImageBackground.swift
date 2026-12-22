import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation
import ImageIO
import Metal
import SwiftUI
import os

enum BlurredBackdropKind: String, CaseIterable, Identifiable, Equatable {
  case adaptiveShot
  case desktopWallpaper
  case frostedLight
  case smokedDark

  var id: String { rawValue }

  var title: String {
    switch self {
    case .adaptiveShot: return tr("截图流光", "Adaptive")
    case .desktopWallpaper: return tr("壁纸模糊", "Wallpaper")
    case .frostedLight: return tr("浅色磨砂", "Light")
    case .smokedDark: return tr("暗夜毛玻璃", "Dark")
    }
  }
}

struct AppleSilkPreset: Identifiable, Equatable {
  let id: Int
  let name: String
  let baseTop: RGBAColor
  let baseBottom: RGBAColor
  let wave1: RGBAColor
  let wave2: RGBAColor
  let wave3: RGBAColor
  let glow: RGBAColor
  let phase: Double

  static let all: [AppleSilkPreset] = [
    .init(
      id: 0, name: tr("索诺玛流光", "Sonoma Horizon"),
      baseTop: .init(r: 0.08, g: 0.16, b: 0.36),
      baseBottom: .init(r: 0.14, g: 0.42, b: 0.56),
      wave1: .init(r: 0.18, g: 0.62, b: 0.78),
      wave2: .init(r: 0.88, g: 0.44, b: 0.34),
      wave3: .init(r: 0.98, g: 0.72, b: 0.38),
      glow: .init(r: 0.48, g: 0.86, b: 0.96),
      phase: 0.2),
    .init(
      id: 1, name: tr("红杉晨曦", "Sequoia Sunrise"),
      baseTop: .init(r: 0.15, g: 0.11, b: 0.34),
      baseBottom: .init(r: 0.46, g: 0.20, b: 0.42),
      wave1: .init(r: 0.94, g: 0.42, b: 0.36),
      wave2: .init(r: 0.98, g: 0.68, b: 0.38),
      wave3: .init(r: 0.34, g: 0.54, b: 0.94),
      glow: .init(r: 0.98, g: 0.82, b: 0.62),
      phase: 1.1),
    .init(
      id: 2, name: tr("太浩琉璃", "Tahoe Glass"),
      baseTop: .init(r: 0.06, g: 0.24, b: 0.52),
      baseBottom: .init(r: 0.12, g: 0.56, b: 0.74),
      wave1: .init(r: 0.36, g: 0.80, b: 0.96),
      wave2: .init(r: 0.58, g: 0.44, b: 0.96),
      wave3: .init(r: 0.78, g: 0.94, b: 0.98),
      glow: .init(r: 0.44, g: 0.92, b: 0.98),
      phase: 2.3),
    .init(
      id: 3, name: tr("蒙特雷峡谷", "Monterey Canyon"),
      baseTop: .init(r: 0.11, g: 0.06, b: 0.26),
      baseBottom: .init(r: 0.34, g: 0.12, b: 0.52),
      wave1: .init(r: 0.66, g: 0.22, b: 0.76),
      wave2: .init(r: 0.92, g: 0.34, b: 0.62),
      wave3: .init(r: 0.26, g: 0.52, b: 0.96),
      glow: .init(r: 0.96, g: 0.60, b: 0.86),
      phase: 3.0),
    .init(
      id: 4, name: tr("鼠尾草丝绸", "Sage Silk"),
      baseTop: .init(r: 0.14, g: 0.26, b: 0.24),
      baseBottom: .init(r: 0.34, g: 0.48, b: 0.42),
      wave1: .init(r: 0.54, g: 0.66, b: 0.56),
      wave2: .init(r: 0.74, g: 0.84, b: 0.76),
      wave3: .init(r: 0.22, g: 0.54, b: 0.52),
      glow: .init(r: 0.84, g: 0.92, b: 0.82),
      phase: 1.7),
    .init(
      id: 5, name: tr("文图拉盛放", "Ventura Bloom"),
      baseTop: .init(r: 0.08, g: 0.18, b: 0.44),
      baseBottom: .init(r: 0.18, g: 0.38, b: 0.76),
      wave1: .init(r: 0.98, g: 0.44, b: 0.28),
      wave2: .init(r: 0.99, g: 0.76, b: 0.30),
      wave3: .init(r: 0.32, g: 0.66, b: 0.98),
      glow: .init(r: 0.99, g: 0.86, b: 0.58),
      phase: 4.1),
    .init(
      id: 6, name: tr("暗夜钛金", "Midnight Titanium"),
      baseTop: .init(r: 0.05, g: 0.06, b: 0.10),
      baseBottom: .init(r: 0.12, g: 0.14, b: 0.20),
      wave1: .init(r: 0.24, g: 0.28, b: 0.40),
      wave2: .init(r: 0.44, g: 0.36, b: 0.68),
      wave3: .init(r: 0.18, g: 0.42, b: 0.58),
      glow: .init(r: 0.58, g: 0.66, b: 0.88),
      phase: 2.8),
    .init(
      id: 7, name: tr("暖金沙丘", "Solar Dune"),
      baseTop: .init(r: 0.94, g: 0.84, b: 0.76),
      baseBottom: .init(r: 0.82, g: 0.68, b: 0.62),
      wave1: .init(r: 0.98, g: 0.72, b: 0.56),
      wave2: .init(r: 0.86, g: 0.54, b: 0.66),
      wave3: .init(r: 0.66, g: 0.72, b: 0.92),
      glow: .init(r: 0.99, g: 0.94, b: 0.86),
      phase: 0.7),
  ]
}

struct SystemWallpaperEntry: Identifiable, Equatable {
  let id: String
  let name: String
  let url: URL
  let isCurrentDesktop: Bool
}

enum SystemWallpaperCatalog {
  private static let thumbCache = OSAllocatedUnfairLock(initialState: [String: CGImage]())
  private static let discoveryCache = OSAllocatedUnfairLock<(time: TimeInterval, entries: [SystemWallpaperEntry])?>(initialState: nil)

  static func discover() -> [SystemWallpaperEntry] {
    let now = ProcessInfo.processInfo.systemUptime
    if let cached = discoveryCache.withLock({ $0 }), now - cached.time < 30 {
      return cached.entries
    }
    var entries = [SystemWallpaperEntry]()
    var seen = Set<String>()

    func appendIfReadable(_ url: URL, name: String, isDesktop: Bool = false) {
      let key = url.standardizedFileURL.path
      guard !seen.contains(key), FileManager.default.isReadableFile(atPath: key) else { return }
      // Confirm it is a readable raster image (not a .madesktop bundle)
      let ext = url.pathExtension.lowercased()
      guard ["heic", "jpg", "jpeg", "png", "tiff", "webp"].contains(ext) else { return }
      seen.insert(key)
      entries.append(SystemWallpaperEntry(id: key, name: name, url: url, isCurrentDesktop: isDesktop))
    }

    if let screen = NSScreen.main,
      let desktopURL = NSWorkspace.shared.desktopImageURL(for: screen)
    {
      appendIfReadable(desktopURL, name: tr("当前桌面", "Current Desktop"), isDesktop: true)
    }

    let preferredNames = [
      "Sonoma.heic",
      "Radial Sky Blue.heic",
      "Mac Blue.heic",
      "Mac Purple.heic",
      "Mac Pink.heic",
      "iMac Blue.heic",
      "iMac Green.heic",
      "iMac Purple.heic",
      "iMac Orange.heic",
    ]
    let sysDir = URL(fileURLWithPath: "/System/Library/Desktop Pictures", isDirectory: true)
    for file in preferredNames {
      let url = sysDir.appendingPathComponent(file)
      let label = (file as NSString).deletingPathExtension
      appendIfReadable(url, name: label)
      if entries.count >= 7 { break }
    }
    let snapshot = entries
    discoveryCache.withLock { $0 = (now, snapshot) }
    return snapshot
  }

  static func thumbnail(for url: URL, maxPixelSize: Int = 140) -> CGImage? {
    let key = "\(url.path)::\(maxPixelSize)"
    if let cached = thumbCache.withLock({ $0[key] }) { return cached }
    guard
      let src = CGImageSourceCreateWithURL(
        url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
      let img = CGImageSourceCreateThumbnailAtIndex(
        src, 0,
        [
          kCGImageSourceCreateThumbnailFromImageAlways: true,
          kCGImageSourceCreateThumbnailWithTransform: true,
          kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ] as CFDictionary)
    else { return nil }
    thumbCache.withLock { $0[key] = img }
    return img
  }
}

enum ImageBackdropFill: Equatable {
  case none
  case appleSilk(Int)
  case systemWallpaper(URL)
  case customImage(URL)
  case gradient(Int)
  case blurred(BlurredBackdropKind)
  case solid(RGBAColor)
}

struct ImageBackgroundStyle: Equatable {
  var fill: ImageBackdropFill = .none
  var padding: Double = 64
  var inset: Double = 0
  var autoBalance: Bool = false
  var cornerRadius: Double = 16
  var shadow: Double = 0.52
  var aspect: FrameAspect = .auto

  var isActive: Bool { fill != .none }
}

enum ImageBackgroundRenderer {
  static let sharedCIContext: CIContext = {
    if let device = MTLCreateSystemDefaultDevice() {
      return CIContext(mtlDevice: device, options: [.cacheIntermediates: false])
    }
    return CIContext(options: [.cacheIntermediates: false])
  }()
  private static var ciContext: CIContext { sharedCIContext }
  private static let silkThumbCache = OSAllocatedUnfairLock(initialState: [Int: CGImage]())
  private struct AnalysisKey: Hashable {
    let id: ObjectIdentifier
    let width: Int
    let height: Int
  }
  struct ImageAnalysis {
    let edgeColor: RGBAColor
    let margins: (top: CGFloat, bottom: CGFloat, left: CGFloat, right: CGFloat)
  }
  private static let analysisCache = OSAllocatedUnfairLock(initialState: [AnalysisKey: ImageAnalysis]())
  private static let wallpaperSourceCache = OSAllocatedUnfairLock(initialState: [String: CGImage]())

  private static func analyze(_ image: CGImage) -> ImageAnalysis {
    let key = AnalysisKey(id: ObjectIdentifier(image), width: image.width, height: image.height)
    if let hit = analysisCache.withLock({ $0[key] }) { return hit }
    let edge = samplePerimeterColor(image) ?? RGBAColor(r: 1, g: 1, b: 1)
    let margins = detectEdgeMargins(in: image, background: edge)
    let result = ImageAnalysis(edgeColor: edge, margins: margins)
    analysisCache.withLock { cache in
      if cache.count >= 16 { cache.removeAll(keepingCapacity: true) }
      cache[key] = result
    }
    return result
  }

  struct LayoutMetrics {
    let canvasSize: CGSize
    let cardRect: CGRect
    let imageRect: CGRect
    let cornerRadiusPx: CGFloat
    let edgeColor: RGBAColor
  }

  static func silkThumbnail(for presetID: Int) -> CGImage? {
    if let cached = silkThumbCache.withLock({ $0[presetID] }) { return cached }
    guard let img = renderAppleSilk(presetID: presetID, size: CGSize(width: 144, height: 108)) else {
      return nil
    }
    silkThumbCache.withLock { $0[presetID] = img }
    return img
  }

  /// Computes exact pixel metrics for both live preview and Retina export.
  static func metrics(
    for imageSize: CGSize, scale: CGFloat, style: ImageBackgroundStyle,
    sourceImage: CGImage? = nil
  ) -> LayoutMetrics {
    let s = max(1, scale)
    let imgW = max(1, imageSize.width)
    let imgH = max(1, imageSize.height)

    guard style.isActive else {
      let rect = CGRect(x: 0, y: 0, width: imgW, height: imgH)
      return LayoutMetrics(
        canvasSize: rect.size, cardRect: rect, imageRect: rect, cornerRadiusPx: 0,
        edgeColor: RGBAColor(r: 1, g: 1, b: 1))
    }

    let analysis = sourceImage.map(analyze)
    let edgeColor = analysis?.edgeColor ?? RGBAColor(r: 1, g: 1, b: 1)

    let insetPx = CGFloat(max(0, min(64, style.inset))) * s
    var extraTop = insetPx
    var extraBottom = insetPx
    var extraLeft = insetPx
    var extraRight = insetPx

    if style.autoBalance, let margins = analysis?.margins {
      let targetH = min(imgW * 0.14, max(margins.left, margins.right))
      let targetV = min(imgH * 0.14, max(margins.top, margins.bottom))
      extraLeft += max(0, targetH - margins.left)
      extraRight += max(0, targetH - margins.right)
      extraTop += max(0, targetV - margins.top)
      extraBottom += max(0, targetV - margins.bottom)
    }

    let cardW = (imgW + extraLeft + extraRight).rounded()
    let cardH = (imgH + extraTop + extraBottom).rounded()
    let padPx = (CGFloat(max(0, min(200, style.padding))) * s).rounded()

    var canvasW = cardW + padPx * 2
    var canvasH = cardH + padPx * 2

    if let targetRatio = style.aspect.ratio {
      let curRatio = canvasW / max(1, canvasH)
      if curRatio < targetRatio {
        canvasW = (canvasH * targetRatio).rounded()
      } else {
        canvasH = (canvasW / targetRatio).rounded()
      }
    }

    // Clamp to Raster.limit safely for very long screenshots
    let totalPixels = canvasW * canvasH
    if totalPixels > CGFloat(Raster.limit) {
      let shrink = sqrt(CGFloat(Raster.limit) / totalPixels)
      canvasW = max(imgW, floor(canvasW * shrink))
      canvasH = max(imgH, floor(canvasH * shrink))
    }

    let cardX = floor((canvasW - cardW) / 2)
    let cardY = floor((canvasH - cardH) / 2)
    let cardRect = CGRect(x: cardX, y: cardY, width: cardW, height: cardH)
    let imageRect = CGRect(
      x: cardRect.minX + extraLeft,
      y: cardRect.minY + extraBottom,
      width: imgW,
      height: imgH)
    let cornerPx = min(
      min(cardW, cardH) * 0.35,
      CGFloat(max(0, min(64, style.cornerRadius))) * s)

    return LayoutMetrics(
      canvasSize: CGSize(width: canvasW, height: canvasH),
      cardRect: cardRect,
      imageRect: imageRect,
      cornerRadiusPx: cornerPx,
      edgeColor: edgeColor)
  }

  static func apply(_ style: ImageBackgroundStyle, to flat: CGImage, scale: CGFloat) throws -> CGImage {
    guard style.isActive else { return flat }
    let s = max(1, scale)
    let m = metrics(
      for: CGSize(width: flat.width, height: flat.height), scale: s, style: style,
      sourceImage: flat)
    let w = max(1, Int(m.canvasSize.width.rounded()))
    let h = max(1, Int(m.canvasSize.height.rounded()))
    guard w <= 32000, h <= 32000, w <= Raster.limit / h else { throw ShotError.large }

    let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    guard
      let ctx = CGContext(
        data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
        space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { throw ShotError.render }

    let canvasRect = CGRect(x: 0, y: 0, width: w, height: h)

    // 1. Backdrop artwork
    if let backdrop = renderBackdropImage(fill: style.fill, size: canvasRect.size, referenceImage: flat) {
      ctx.interpolationQuality = .high
      ctx.draw(backdrop, in: canvasRect)
    } else {
      ctx.setFillColor(RGBAColor.slate.ciColor.cgColor(in: cs))
      ctx.fill(canvasRect)
    }

    let cardPath = CGPath(
      roundedRect: m.cardRect, cornerWidth: m.cornerRadiusPx, cornerHeight: m.cornerRadiusPx,
      transform: nil)

    // 2. Two-layer macOS elevation shadow
    if style.shadow > 0.01 {
      let sh = CGFloat(min(1, max(0, style.shadow)))
      ctx.saveGState()
      ctx.setFillColor(CGColor(colorSpace: cs, components: [0, 0, 0, 1])!)
      ctx.setShadow(
        offset: CGSize(width: 0, height: -10 * s * sh),
        blur: 32 * s * sh,
        color: CGColor(colorSpace: cs, components: [0, 0, 0, 0.38 * sh])!)
      ctx.addPath(cardPath)
      ctx.fillPath()
      ctx.setShadow(
        offset: CGSize(width: 0, height: -2 * s * sh),
        blur: 8 * s * sh,
        color: CGColor(colorSpace: cs, components: [0, 0, 0, 0.22 * sh])!)
      ctx.addPath(cardPath)
      ctx.fillPath()
      ctx.restoreGState()
    }

    // 3. Rounded card clip + inset/auto-balance fill + sharp 1:1 screenshot
    ctx.saveGState()
    ctx.addPath(cardPath)
    ctx.clip()
    ctx.setFillColor(m.edgeColor.ciColor.cgColor(in: cs))
    ctx.fill(m.cardRect)
    ctx.interpolationQuality = .high
    ctx.draw(flat, in: m.imageRect)
    ctx.restoreGState()

    // 4. Subtle glass rim highlight
    ctx.saveGState()
    ctx.addPath(cardPath)
    ctx.setStrokeColor(CGColor(colorSpace: cs, components: [1, 1, 1, 0.22])!)
    ctx.setLineWidth(max(1, 0.75 * s))
    ctx.strokePath()
    ctx.restoreGState()

    guard let out = ctx.makeImage() else { throw ShotError.render }
    return out
  }

  static func renderBackdropImage(
    fill: ImageBackdropFill, size: CGSize, referenceImage: CGImage?
  ) -> CGImage? {
    let w = max(8, Int(size.width.rounded()))
    let h = max(8, Int(size.height.rounded()))
    let rect = CGRect(x: 0, y: 0, width: w, height: h)
    switch fill {
    case .none:
      return nil
    case .appleSilk(let idx):
      return renderAppleSilk(presetID: idx, size: rect.size)
    case .systemWallpaper(let url), .customImage(let url):
      return renderImageFill(url: url, size: rect.size, blurSigma: 0)
    case .gradient(let idx):
      let ci = makeGradientCI(index: idx, size: rect.size)
      return ciContext.createCGImage(ci, from: rect)
    case .solid(let color):
      let ci = CIImage(color: color.ciColor).cropped(to: rect)
      return ciContext.createCGImage(ci, from: rect)
    case .blurred(let kind):
      return renderBlurredBackdrop(kind: kind, size: rect.size, referenceImage: referenceImage)
    }
  }

  /// Renders organic multi-wave Apple-wallpaper-style silk/ribbon artwork at arbitrary resolution.
  private static func renderAppleSilk(presetID: Int, size: CGSize) -> CGImage? {
    let preset = AppleSilkPreset.all.first { $0.id == presetID } ?? AppleSilkPreset.all[0]
    let w = max(16, Int(size.width.rounded()))
    let h = max(16, Int(size.height.rounded()))
    let fw = CGFloat(w)
    let fh = CGFloat(h)
    let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    guard
      let ctx = CGContext(
        data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
        space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return nil }

    // Base diagonal silk gradient
    let baseColors = [
      preset.baseTop.ciColor.cgColor(in: cs),
      preset.baseBottom.ciColor.cgColor(in: cs),
    ] as CFArray
    if let grad = CGGradient(colorsSpace: cs, colors: baseColors, locations: [0, 1]) {
      ctx.drawLinearGradient(
        grad, start: CGPoint(x: 0, y: fh), end: CGPoint(x: fw, y: 0), options: [])
    }

    let p = preset.phase

    func drawRibbon(
      yStart: CGFloat, yMid1: CGFloat, yMid2: CGFloat, yEnd: CGFloat,
      thickness: CGFloat, color: RGBAColor, alpha: CGFloat
    ) {
      let path = CGMutablePath()
      path.move(to: CGPoint(x: -fw * 0.1, y: fh * yStart))
      path.addCurve(
        to: CGPoint(x: fw * 1.1, y: fh * yEnd),
        control1: CGPoint(x: fw * 0.32, y: fh * yMid1),
        control2: CGPoint(x: fw * 0.68, y: fh * yMid2))
      path.addLine(to: CGPoint(x: fw * 1.1, y: fh * (yEnd - thickness)))
      path.addCurve(
        to: CGPoint(x: -fw * 0.1, y: fh * (yStart - thickness)),
        control1: CGPoint(x: fw * 0.66, y: fh * (yMid2 - thickness * 0.85)),
        control2: CGPoint(x: fw * 0.34, y: fh * (yMid1 - thickness * 1.15)))
      path.closeSubpath()

      ctx.saveGState()
      ctx.addPath(path)
      ctx.clip()
      let ribbonColors = [
        CGColor(colorSpace: cs, components: [color.r, color.g, color.b, Double(alpha)])!,
        CGColor(colorSpace: cs, components: [color.r, color.g, color.b, Double(alpha * 0.12)])!,
      ] as CFArray
      if let rg = CGGradient(colorsSpace: cs, colors: ribbonColors, locations: [0, 1]) {
        ctx.drawLinearGradient(
          rg, start: CGPoint(x: fw * 0.2, y: fh * yStart),
          end: CGPoint(x: fw * 0.8, y: fh * (yEnd - thickness)), options: [])
      }
      ctx.restoreGState()
    }

    let s1 = CGFloat(sin(p) * 0.12)
    let c1 = CGFloat(cos(p) * 0.12)

    drawRibbon(
      yStart: 0.72 + s1, yMid1: 0.96, yMid2: 0.34, yEnd: 0.62 - s1,
      thickness: 0.52, color: preset.wave1, alpha: 0.78)
    drawRibbon(
      yStart: 0.48 - c1, yMid1: 0.16, yMid2: 0.84, yEnd: 0.42 + c1,
      thickness: 0.44, color: preset.wave2, alpha: 0.76)
    drawRibbon(
      yStart: 0.28 + c1, yMid1: 0.62, yMid2: 0.12, yEnd: 0.82 - s1,
      thickness: 0.34, color: preset.wave3, alpha: 0.68)

    // Luminous ambient radial bloom
    let glowColors = [
      CGColor(colorSpace: cs, components: [preset.glow.r, preset.glow.g, preset.glow.b, 0.52])!,
      CGColor(colorSpace: cs, components: [preset.glow.r, preset.glow.g, preset.glow.b, 0.0])!,
    ] as CFArray
    if let rg = CGGradient(colorsSpace: cs, colors: glowColors, locations: [0, 1]) {
      let center = CGPoint(x: fw * (0.72 - s1), y: fh * (0.74 + c1))
      ctx.drawRadialGradient(
        rg, startCenter: center, startRadius: 0, endCenter: center,
        endRadius: max(fw, fh) * 0.62, options: [])
    }

    guard let raw = ctx.makeImage() else { return nil }
    // Gentle Gaussian silk softening so curves blend like real Apple mesh wallpapers
    let ci = CIImage(cgImage: raw)
      .clampedToExtent()
      .applyingGaussianBlur(sigma: Double(min(fw, fh)) * 0.038)
      .cropped(to: CGRect(x: 0, y: 0, width: w, height: h))
    return ciContext.createCGImage(ci, from: CGRect(x: 0, y: 0, width: w, height: h)) ?? raw
  }

  private static func renderImageFill(url: URL, size: CGSize, blurSigma: Double) -> CGImage? {
    let rect = CGRect(origin: .zero, size: size)
    let maxTarget = max(512, Int(ceil(max(size.width, size.height))))
    let bucket = maxTarget <= 1280 ? 1280 : (maxTarget <= 2560 ? 2560 : 4096)
    let cacheKey = "\(url.standardizedFileURL.path)::\(bucket)"
    let cg: CGImage?
    if let hit = wallpaperSourceCache.withLock({ $0[cacheKey] }) {
      cg = hit
    } else if let src = CGImageSourceCreateWithURL(
      url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
      let decoded = CGImageSourceCreateThumbnailAtIndex(
        src, 0,
        [
          kCGImageSourceCreateThumbnailFromImageAlways: true,
          kCGImageSourceCreateThumbnailWithTransform: true,
          kCGImageSourceThumbnailMaxPixelSize: bucket,
        ] as CFDictionary)
    {
      wallpaperSourceCache.withLock { cache in
        if cache.count >= 12 { cache.removeAll(keepingCapacity: true) }
        cache[cacheKey] = decoded
      }
      cg = decoded
    } else {
      cg = nil
    }
    guard let cg else { return nil }
    let img = CIImage(cgImage: cg)
    guard !img.extent.isEmpty else { return nil }
    let scale = max(size.width / img.extent.width, size.height / img.extent.height)
    let w = img.extent.width * scale
    let h = img.extent.height * scale
    let tx = (size.width - w) / 2 - img.extent.minX * scale
    let ty = (size.height - h) / 2 - img.extent.minY * scale
    var placed = img.transformed(by: CGAffineTransform(a: scale, b: 0, c: 0, d: scale, tx: tx, ty: ty))
      .cropped(to: rect)
    if blurSigma > 0.1 {
      placed = placed.clampedToExtent().applyingGaussianBlur(sigma: blurSigma).cropped(to: rect)
    }
    return ciContext.createCGImage(placed, from: rect)
  }

  private static func renderBlurredBackdrop(
    kind: BlurredBackdropKind, size: CGSize, referenceImage: CGImage?
  ) -> CGImage? {
    let rect = CGRect(origin: .zero, size: size)
    let sigma = Double(min(size.width, size.height)) * 0.075
    switch kind {
    case .adaptiveShot:
      if let referenceImage {
        let base = CIImage(cgImage: referenceImage)
        let scale = max(size.width / max(1, base.extent.width), size.height / max(1, base.extent.height))
        let w = base.extent.width * scale
        let h = base.extent.height * scale
        let tx = (size.width - w) / 2 - base.extent.minX * scale
        let ty = (size.height - h) / 2 - base.extent.minY * scale
        let scaled = base.transformed(by: CGAffineTransform(a: scale, b: 0, c: 0, d: scale, tx: tx, ty: ty))
        let boosted = scaled.applyingFilter(
          "CIColorControls",
          parameters: [kCIInputSaturationKey: 1.55, kCIInputContrastKey: 1.08])
        let blurred = boosted.clampedToExtent().applyingGaussianBlur(sigma: sigma).cropped(to: rect)
        return ciContext.createCGImage(blurred, from: rect)
      }
      return renderAppleSilk(presetID: 0, size: size)
    case .desktopWallpaper:
      if let first = SystemWallpaperCatalog.discover().first,
        let img = renderImageFill(url: first.url, size: size, blurSigma: sigma)
      {
        return img
      }
      return renderAppleSilk(presetID: 2, size: size)
    case .frostedLight:
      let base = makeGradientCI(index: 7, size: size)
      let veil = CIImage(color: CIColor(red: 1, green: 1, blue: 1, alpha: 0.42)).cropped(to: rect)
      return ciContext.createCGImage(veil.composited(over: base).cropped(to: rect), from: rect)
    case .smokedDark:
      let base = makeGradientCI(index: 10, size: size)
      let veil = CIImage(color: CIColor(red: 0.05, green: 0.06, blue: 0.09, alpha: 0.45)).cropped(to: rect)
      return ciContext.createCGImage(veil.composited(over: base).cropped(to: rect), from: rect)
    }
  }

  private static func makeGradientCI(index: Int, size: CGSize) -> CIImage {
    let rect = CGRect(origin: .zero, size: size)
    let preset = GradientPreset.all.first { $0.id == index } ?? GradientPreset.all[0]
    let linear = CIFilter.linearGradient()
    linear.point0 = CGPoint(x: 0, y: size.height)
    linear.color0 = preset.topLeft.ciColor
    linear.point1 = CGPoint(x: size.width, y: 0)
    linear.color1 = preset.bottomRight.ciColor
    let base = (linear.outputImage ?? CIImage(color: preset.topLeft.ciColor)).cropped(to: rect)

    let radial = CIFilter.radialGradient()
    radial.center = CGPoint(x: size.width * 0.78, y: size.height * 0.80)
    radial.radius0 = 0
    radial.radius1 = Float(max(size.width, size.height) * 0.72)
    radial.color0 = CIColor(
      red: preset.accent.r, green: preset.accent.g, blue: preset.accent.b, alpha: 0.46)
    radial.color1 = CIColor(
      red: preset.accent.r, green: preset.accent.g, blue: preset.accent.b, alpha: 0)
    if let glow = radial.outputImage?.cropped(to: rect) {
      return glow.composited(over: base).cropped(to: rect)
    }
    return base
  }

  /// Samples perimeter pixels of `image` to estimate the dominant card edge color for Inset & Auto-balance.
  private static func samplePerimeterColor(_ image: CGImage) -> RGBAColor? {
    let w = min(64, max(4, image.width))
    let h = min(64, max(4, image.height))
    var bytes = [UInt8](repeating: 0, count: w * h * 4)
    let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    guard
      let ctx = CGContext(
        data: &bytes, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
        space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return nil }
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
    var rs = [UInt8]()
    var gs = [UInt8]()
    var bs = [UInt8]()
    for x in 0..<w {
      for y in [0, h - 1] {
        let i = (y * w + x) * 4
        rs.append(bytes[i]); gs.append(bytes[i + 1]); bs.append(bytes[i + 2])
      }
    }
    for y in 1..<(h - 1) {
      for x in [0, w - 1] {
        let i = (y * w + x) * 4
        rs.append(bytes[i]); gs.append(bytes[i + 1]); bs.append(bytes[i + 2])
      }
    }
    guard !rs.isEmpty else { return nil }
    rs.sort(); gs.sort(); bs.sort()
    let mid = rs.count / 2
    return RGBAColor(
      r: Double(rs[mid]) / 255.0,
      g: Double(gs[mid]) / 255.0,
      b: Double(bs[mid]) / 255.0)
  }

  private static func detectEdgeMargins(
    in image: CGImage, background: RGBAColor
  ) -> (top: CGFloat, bottom: CGFloat, left: CGFloat, right: CGFloat) {
    let sw = min(96, max(8, image.width))
    let sh = min(96, max(8, image.height))
    var bytes = [UInt8](repeating: 0, count: sw * sh * 4)
    let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    guard
      let ctx = CGContext(
        data: &bytes, width: sw, height: sh, bitsPerComponent: 8, bytesPerRow: sw * 4,
        space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return (0, 0, 0, 0) }
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: sw, height: sh))

    let br = Int((background.r * 255).rounded())
    let bg = Int((background.g * 255).rounded())
    let bb = Int((background.b * 255).rounded())
    let tol = 22

    func isBg(_ x: Int, _ y: Int) -> Bool {
      let i = (y * sw + x) * 4
      return abs(Int(bytes[i]) - br) <= tol
        && abs(Int(bytes[i + 1]) - bg) <= tol
        && abs(Int(bytes[i + 2]) - bb) <= tol
    }

    var top = 0
    while top < sh / 3, (0..<sw).allSatisfy({ isBg($0, top) }) { top += 1 }
    var bottom = 0
    while bottom < sh / 3, (0..<sw).allSatisfy({ isBg($0, sh - 1 - bottom) }) { bottom += 1 }
    var left = 0
    while left < sw / 3, (0..<sh).allSatisfy({ isBg(left, $0) }) { left += 1 }
    var right = 0
    while right < sw / 3, (0..<sh).allSatisfy({ isBg(sw - 1 - right, $0) }) { right += 1 }

    let scaleX = CGFloat(image.width) / CGFloat(sw)
    let scaleY = CGFloat(image.height) / CGFloat(sh)
    return (
      top: CGFloat(top) * scaleY,
      bottom: CGFloat(bottom) * scaleY,
      left: CGFloat(left) * scaleX,
      right: CGFloat(right) * scaleX
    )
  }
}

private extension CIColor {
  func cgColor(in space: CGColorSpace) -> CGColor {
    CGColor(colorSpace: space, components: [red, green, blue, alpha])
      ?? CGColor(gray: 0.15, alpha: 1)
  }
}
