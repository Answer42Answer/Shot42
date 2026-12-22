import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation
import SwiftUI

struct RGBAColor: Equatable, Codable, Hashable {
  var r: Double
  var g: Double
  var b: Double
  var a: Double = 1.0

  var ciColor: CIColor { CIColor(red: r, green: g, blue: b, alpha: a) }
  var swiftUIColor: Color { Color(.sRGB, red: r, green: g, blue: b, opacity: a) }

  static let iris = RGBAColor(r: 0.41, g: 0.31, b: 0.90)
  static let slate = RGBAColor(r: 0.12, g: 0.14, b: 0.18)

  static let solidPresets: [RGBAColor] = [
    RGBAColor(r: 0.08, g: 0.09, b: 0.12),
    RGBAColor(r: 0.16, g: 0.19, b: 0.25),
    RGBAColor(r: 0.96, g: 0.97, b: 0.98),
    RGBAColor(r: 0.91, g: 0.93, b: 0.97),
    RGBAColor(r: 0.36, g: 0.27, b: 0.85),
    RGBAColor(r: 0.18, g: 0.49, b: 0.96),
    RGBAColor(r: 0.08, g: 0.68, b: 0.64),
    RGBAColor(r: 0.17, g: 0.72, b: 0.45),
    RGBAColor(r: 0.95, g: 0.62, b: 0.18),
    RGBAColor(r: 0.92, g: 0.30, b: 0.38),
    RGBAColor(r: 0.80, g: 0.28, b: 0.72),
    RGBAColor(r: 0.98, g: 0.89, b: 0.78),
  ]
}

struct GradientPreset: Identifiable, Equatable {
  let id: Int
  let name: String
  let topLeft: RGBAColor
  let bottomRight: RGBAColor
  let accent: RGBAColor

  static let all: [GradientPreset] = [
    .init(id: 0, name: "Iris Dusk", topLeft: .init(r: 0.28, g: 0.21, b: 0.72), bottomRight: .init(r: 0.62, g: 0.36, b: 0.88), accent: .init(r: 0.32, g: 0.68, b: 0.98)),
    .init(id: 1, name: "Ocean Glass", topLeft: .init(r: 0.09, g: 0.35, b: 0.78), bottomRight: .init(r: 0.16, g: 0.74, b: 0.84), accent: .init(r: 0.56, g: 0.86, b: 0.98)),
    .init(id: 2, name: "Sunset Coral", topLeft: .init(r: 0.96, g: 0.43, b: 0.36), bottomRight: .init(r: 0.98, g: 0.76, b: 0.40), accent: .init(r: 0.88, g: 0.32, b: 0.64)),
    .init(id: 3, name: "Aurora Mint", topLeft: .init(r: 0.12, g: 0.58, b: 0.56), bottomRight: .init(r: 0.45, g: 0.84, b: 0.68), accent: .init(r: 0.25, g: 0.52, b: 0.92)),
    .init(id: 4, name: "Midnight Blue", topLeft: .init(r: 0.06, g: 0.09, b: 0.20), bottomRight: .init(r: 0.17, g: 0.26, b: 0.48), accent: .init(r: 0.36, g: 0.46, b: 0.90)),
    .init(id: 5, name: "Rose Quartz", topLeft: .init(r: 0.95, g: 0.73, b: 0.82), bottomRight: .init(r: 0.71, g: 0.68, b: 0.96), accent: .init(r: 0.98, g: 0.86, b: 0.78)),
    .init(id: 6, name: "Warm Sand", topLeft: .init(r: 0.95, g: 0.88, b: 0.80), bottomRight: .init(r: 0.85, g: 0.76, b: 0.68), accent: .init(r: 0.98, g: 0.94, b: 0.88)),
    .init(id: 7, name: "Nordic Mist", topLeft: .init(r: 0.79, g: 0.86, b: 0.94), bottomRight: .init(r: 0.64, g: 0.73, b: 0.86), accent: .init(r: 0.91, g: 0.94, b: 0.98)),
    .init(id: 8, name: "Berry Neon", topLeft: .init(r: 0.56, g: 0.13, b: 0.56), bottomRight: .init(r: 0.94, g: 0.32, b: 0.52), accent: .init(r: 0.98, g: 0.62, b: 0.34)),
    .init(id: 9, name: "Emerald Dark", topLeft: .init(r: 0.05, g: 0.22, b: 0.20), bottomRight: .init(r: 0.12, g: 0.48, b: 0.40), accent: .init(r: 0.26, g: 0.72, b: 0.56)),
    .init(id: 10, name: "Carbon Silk", topLeft: .init(r: 0.12, g: 0.13, b: 0.16), bottomRight: .init(r: 0.25, g: 0.27, b: 0.32), accent: .init(r: 0.38, g: 0.40, b: 0.48)),
    .init(id: 11, name: "Peach Sky", topLeft: .init(r: 0.55, g: 0.72, b: 0.98), bottomRight: .init(r: 0.98, g: 0.74, b: 0.66), accent: .init(r: 0.98, g: 0.88, b: 0.76)),
  ]
}

enum BackgroundFill: Equatable {
  case none
  case gradient(Int)
  case solid(RGBAColor)
  case image(URL)
}

enum FrameAspect: String, CaseIterable, Identifiable, Equatable {
  case auto
  case w16x9
  case v9x16
  case s1x1
  case c4x3
  case p4x5

  var id: String { rawValue }

  var title: String {
    switch self {
    case .auto: return tr("原始比例", "Auto")
    case .w16x9: return "16:9"
    case .v9x16: return tr("9:16 竖屏", "9:16 Vertical")
    case .s1x1: return tr("1:1 方形", "1:1 Square")
    case .c4x3: return "4:3"
    case .p4x5: return "4:5"
    }
  }

  var ratio: CGFloat? {
    switch self {
    case .auto: return nil
    case .w16x9: return 16.0 / 9.0
    case .v9x16: return 9.0 / 16.0
    case .s1x1: return 1.0
    case .c4x3: return 4.0 / 3.0
    case .p4x5: return 4.0 / 5.0
    }
  }
}

struct VideoFrameStyle: Equatable {
  var background: BackgroundFill = .none
  var aspect: FrameAspect = .auto
  var padding: Double = 0.08
  var cornerRadius: Double = 0.035
  var shadow: Double = 0.42

  var isActive: Bool {
    background != .none || aspect != .auto
  }

  static func even(_ value: CGFloat) -> CGFloat {
    max(32, floor(value / 2) * 2)
  }

  func outputSize(for sourceSize: CGSize, maxDimension: CGFloat = 3840) -> CGSize {
    let srcW = max(32, sourceSize.width)
    let srcH = max(32, sourceSize.height)
    guard isActive else { return CGSize(width: Self.even(srcW), height: Self.even(srcH)) }

    let padScale = background == .none ? 1.0 : (1.0 / max(0.45, 1.0 - padding * 2.0))
    var targetW = srcW * padScale
    var targetH = srcH * padScale

    if let targetRatio = aspect.ratio {
      let currentRatio = targetW / targetH
      if currentRatio < targetRatio {
        targetW = targetH * targetRatio
      } else {
        targetH = targetW / targetRatio
      }
    }

    let cap = min(1.0, maxDimension / max(targetW, targetH))
    return CGSize(width: Self.even(targetW * cap), height: Self.even(targetH * cap))
  }

  /// Destination rectangle (Core Image bottom-left origin) where the video frame is placed.
  func contentRect(for sourceSize: CGSize, in canvasSize: CGSize) -> CGRect {
    let pad = background == .none ? 0.0 : min(0.28, max(0.0, padding))
    let availW = max(16, canvasSize.width * (1.0 - pad * 2.0))
    let availH = max(16, canvasSize.height * (1.0 - pad * 2.0))
    let scale = min(availW / max(1, sourceSize.width), availH / max(1, sourceSize.height))
    let drawW = sourceSize.width * scale
    let drawH = sourceSize.height * scale
    return CGRect(
      x: ((canvasSize.width - drawW) / 2).rounded(),
      y: ((canvasSize.height - drawH) / 2).rounded(),
      width: drawW.rounded(),
      height: drawH.rounded())
  }

  /// Normalized top-left content rect inside `[0, 1] x [0, 1]` for SwiftUI overlay alignment.
  func normalizedContentRect(for sourceSize: CGSize) -> CGRect {
    let canvas = outputSize(for: sourceSize)
    let rect = contentRect(for: sourceSize, in: canvas)
    return CGRect(
      x: rect.minX / canvas.width,
      y: (canvas.height - rect.maxY) / canvas.height,
      width: rect.width / canvas.width,
      height: rect.height / canvas.height)
  }
}

/// Thread-safe, GPU-friendly background + rounded-shadow compositor for `AVVideoComposition`.
final class FrameStyleCompositor: @unchecked Sendable {
  let style: VideoFrameStyle
  let sourceSize: CGSize
  let canvasSize: CGSize
  let destRect: CGRect
  private let bakedBaseCI: CIImage
  private let cornerMaskCI: CIImage?

  init(style: VideoFrameStyle, sourceSize: CGSize) {
    self.style = style
    self.sourceSize = sourceSize
    let canvas = style.outputSize(for: sourceSize)
    self.canvasSize = canvas
    let rect = style.contentRect(for: sourceSize, in: canvas)
    self.destRect = rect
    let canvasRect = CGRect(origin: .zero, size: canvas)
    let rawBackground = Self.makeBackground(style.background, size: canvas).cropped(to: canvasRect)

    let radius =
      style.background == .none
      ? 0 : CGFloat(style.cornerRadius) * min(rect.width, rect.height)
    let ciCtx = ImageBackgroundRenderer.sharedCIContext
    if radius >= 1 {
      let gen = CIFilter.roundedRectangleGenerator()
      gen.extent = rect
      gen.radius = Float(radius)
      gen.color = CIColor(red: 1, green: 1, blue: 1, alpha: 1)
      if let mask = gen.outputImage?.cropped(to: rect),
        let bakedMask = ciCtx.createCGImage(mask, from: rect)
      {
        self.cornerMaskCI = CIImage(cgImage: bakedMask)
          .transformed(by: CGAffineTransform(translationX: rect.minX, y: rect.minY))
      } else {
        self.cornerMaskCI = gen.outputImage
      }
    } else {
      self.cornerMaskCI = nil
    }

    var combined = rawBackground
    if style.background != .none && style.shadow > 0.01 {
      let blurRadius = Float(max(8, min(rect.width, rect.height) * 0.032 * style.shadow))
      let alpha = CGFloat(min(0.75, style.shadow * 0.72))
      let shape: CIImage
      if radius >= 1 {
        let gen = CIFilter.roundedRectangleGenerator()
        gen.extent = rect
        gen.radius = Float(radius)
        gen.color = CIColor(red: 0, green: 0, blue: 0, alpha: alpha)
        shape = gen.outputImage ?? CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: alpha)).cropped(to: rect)
      } else {
        shape = CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: alpha)).cropped(to: rect)
      }
      let offsetY = -CGFloat(blurRadius) * 0.35
      let blurred = shape
        .transformed(by: CGAffineTransform(translationX: 0, y: offsetY))
        .applyingGaussianBlur(sigma: Double(blurRadius))
        .cropped(to: canvasRect)
      combined = blurred.composited(over: rawBackground).cropped(to: canvasRect)
    }

    // Pre-bake background + heavy Gaussian drop shadow ONCE per session instead of every frame.
    if let baked = ciCtx.createCGImage(combined, from: canvasRect) {
      self.bakedBaseCI = CIImage(cgImage: baked)
    } else {
      self.bakedBaseCI = combined
    }
  }

  func composite(_ frame: CIImage) -> CIImage {
    let canvasRect = CGRect(origin: .zero, size: canvasSize)
    let ext = frame.extent
    let sx = destRect.width / max(1, ext.width)
    let sy = destRect.height / max(1, ext.height)
    let tx = destRect.minX - ext.minX * sx
    let ty = destRect.minY - ext.minY * sy
    var placed = frame.transformed(by: CGAffineTransform(a: sx, b: 0, c: 0, d: sy, tx: tx, ty: ty))
      .cropped(to: destRect)

    if let mask = cornerMaskCI {
      let blend = CIFilter.blendWithAlphaMask()
      blend.inputImage = placed
      blend.backgroundImage = CIImage.empty()
      blend.maskImage = mask
      placed = blend.outputImage?.cropped(to: destRect) ?? placed
    }

    return placed.composited(over: bakedBaseCI).cropped(to: canvasRect)
  }

  private static func makeBackground(_ fill: BackgroundFill, size: CGSize) -> CIImage {
    let rect = CGRect(origin: .zero, size: size)
    switch fill {
    case .none:
      return CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: 1)).cropped(to: rect)
    case .solid(let color):
      return CIImage(color: color.ciColor).cropped(to: rect)
    case .gradient(let index):
      let preset = GradientPreset.all.first { $0.id == index } ?? GradientPreset.all[0]
      let linear = CIFilter.linearGradient()
      linear.point0 = CGPoint(x: 0, y: size.height)
      linear.color0 = preset.topLeft.ciColor
      linear.point1 = CGPoint(x: size.width, y: 0)
      linear.color1 = preset.bottomRight.ciColor
      let base = (linear.outputImage ?? CIImage(color: preset.topLeft.ciColor)).cropped(to: rect)

      let radial = CIFilter.radialGradient()
      radial.center = CGPoint(x: size.width * 0.78, y: size.height * 0.82)
      radial.radius0 = 0
      radial.radius1 = Float(max(size.width, size.height) * 0.72)
      radial.color0 = CIColor(
        red: preset.accent.r, green: preset.accent.g, blue: preset.accent.b, alpha: 0.42)
      radial.color1 = CIColor(
        red: preset.accent.r, green: preset.accent.g, blue: preset.accent.b, alpha: 0)
      if let glow = radial.outputImage?.cropped(to: rect) {
        return glow.composited(over: base).cropped(to: rect)
      }
      return base
    case .image(let url):
      if let img = CIImage(contentsOf: url, options: [.applyOrientationProperty: true]),
        !img.extent.isEmpty
      {
        let scale = max(size.width / img.extent.width, size.height / img.extent.height)
        let w = img.extent.width * scale
        let h = img.extent.height * scale
        let tx = (size.width - w) / 2 - img.extent.minX * scale
        let ty = (size.height - h) / 2 - img.extent.minY * scale
        return img.transformed(by: CGAffineTransform(a: scale, b: 0, c: 0, d: scale, tx: tx, ty: ty))
          .cropped(to: rect)
      }
      return CIImage(color: RGBAColor.slate.ciColor).cropped(to: rect)
    }
  }
}
