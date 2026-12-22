import AppKit
import SwiftUI
import UniformTypeIdentifiers

enum QuickFlashKind: Equatable {
  case success, loading, error
}

struct QuickVideoPayload {
  let take: FilmTake
  var fileURL: URL
  let duration: Double
  var isGIF: Bool

  static var deliveryDirectory: URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("Shot42QuickMedia", isDirectory: true)
  }

  static func purgeAbandonedFiles() {
    try? FileManager.default.removeItem(at: deliveryDirectory)
  }

  /// Stage a persistent copy outside `MovieWorkspace` so copied/dragged/opened files
  /// remain valid even after Quick Access closes or auto-dismisses.
  static func stageDeliveryCopy(from source: URL, isGIF: Bool) throws -> URL {
    let dir = deliveryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let stamp = Date.now.formatted(.iso8601.year().month().day().time(includingFractionalSeconds: false))
      .replacingOccurrences(of: ":", with: "-")
    let dest = dir.appendingPathComponent("\(ShotBrand.name) \(stamp).\(isGIF ? "gif" : "mp4")")
    do {
      // O(1) APFS hard link avoids copying multi-hundred-MB recordings on the same volume.
      try FileManager.default.linkItem(at: source, to: dest)
    } catch {
      try FileManager.default.copyItem(at: source, to: dest)
    }
    return dest
  }

  func provider() -> NSItemProvider {
    let provider = NSItemProvider()
    let baseName =
      ShotBrand.name + " "
      + Date.now.formatted(.iso8601.year().month().day().time(includingFractionalSeconds: false))
      .replacingOccurrences(of: ":", with: "-")
    provider.suggestedName = baseName
    let utType: UTType = isGIF ? .gif : .mpeg4Movie
    let sourceURL = fileURL
    let gif = isGIF
    provider.registerFileRepresentation(
      forTypeIdentifier: utType.identifier, fileOptions: [], visibility: .all
    ) { done in
      do {
        let staged = try Self.stageDeliveryCopy(from: sourceURL, isGIF: gif)
        done(staged, false, nil)
      } catch {
        done(sourceURL, false, nil)
      }
      return nil
    }
    return provider
  }
}

struct QuickItem: Identifiable {
  let id = UUID()
  let safe: SafeImage
  let layers: PreviewLayers?
  let screen: NSScreen?
  var video: QuickVideoPayload? = nil
  var flashMessage: String? = nil
  var flashKind: QuickFlashKind = .success
  var isBusy = false
}

@MainActor
final class QuickAccessModel: ObservableObject {
  static let maxItems = 5
  static let cardWidth: CGFloat = 192
  static let cardHeight: CGFloat = 124
  static let cardSpacing: CGFloat = 10
  static let outerPadding: CGFloat = 14
  static let handleAreaHeight: CGFloat = 24
  static let peekSize = CGSize(width: 146, height: 26)

  @Published var items: [QuickItem] = []
  @Published var isCollapsed = false
  @Published var corner: Int = 2
  @Published var dragTranslation: CGFloat = 0

  var onAction: ((UUID, String) -> Void)?
  var onHoverChanged: ((Bool) -> Void)?
  var onCollapseChanged: ((Bool) -> Void)?
  var onLayoutChanged: (() -> Void)?

  var isBottomCorner: Bool { corner >= 2 }
  var isLeftCorner: Bool { corner % 2 == 0 }

  func push(_ item: QuickItem) {
    let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    let update = {
      self.items.insert(item, at: 0)
      if self.items.count > Self.maxItems {
        self.items.removeLast(self.items.count - Self.maxItems)
      }
      self.isCollapsed = false
      self.dragTranslation = 0
    }
    if reduce {
      update()
    } else {
      withAnimation(.spring(response: 0.34, dampingFraction: 0.82), update)
    }
    onLayoutChanged?()
  }

  func remove(_ id: UUID) {
    let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    let update = {
      self.items.removeAll { $0.id == id }
      if self.items.isEmpty {
        self.isCollapsed = false
        self.dragTranslation = 0
      }
    }
    if reduce {
      update()
    } else {
      withAnimation(.spring(response: 0.28, dampingFraction: 0.86), update)
    }
    onLayoutChanged?()
  }

  func removeAll() {
    items.removeAll()
    isCollapsed = false
    dragTranslation = 0
  }

  func flash(_ text: String, kind: QuickFlashKind = .success, for id: UUID) {
    guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
    items[idx].flashMessage = text
    items[idx].flashKind = kind
    items[idx].isBusy = kind == .loading
    guard kind != .loading else { return }
    Task { @MainActor [weak self] in
      try? await Task.sleep(for: .milliseconds(1250))
      guard let self, let current = self.items.firstIndex(where: { $0.id == id }),
        self.items[current].flashMessage == text
      else { return }
      self.items[current].flashMessage = nil
      self.items[current].isBusy = false
    }
  }

  func setCollapsed(_ collapsed: Bool) {
    let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    let update = {
      self.isCollapsed = collapsed
      self.dragTranslation = 0
    }
    if reduce {
      update()
    } else {
      withAnimation(.spring(response: 0.34, dampingFraction: 0.84), update)
    }
    onCollapseChanged?(collapsed)
  }

  static func panelFrame(itemCount: Int, corner: Int, visibleFrame s: CGRect) -> CGRect {
    let count = max(1, min(maxItems, itemCount))
    let totalW = cardWidth + outerPadding * 2
    let cardsH =
      CGFloat(count) * cardHeight + CGFloat(max(0, count - 1)) * cardSpacing
    let totalH = min(
      s.height - 12,
      cardsH + handleAreaHeight + outerPadding * 2 + 4)
    let x = corner % 2 == 0 ? s.minX + 4 : s.maxX - totalW - 4
    let y = corner >= 2 ? s.minY : s.maxY - totalH
    return CGRect(x: floor(x), y: floor(y), width: totalW, height: ceil(totalH))
  }

  func collapsedHitRect(in bounds: CGRect, isFlipped: Bool) -> CGRect {
    let hitW = min(bounds.width, Self.peekSize.width + Self.outerPadding * 2)
    let hitH: CGFloat = Self.peekSize.height + 12
    let x = isLeftCorner ? bounds.minX : bounds.maxX - hitW
    let atMinY = isFlipped ? !isBottomCorner : isBottomCorner
    let y = atMinY ? bounds.minY : bounds.maxY - hitH
    return CGRect(x: x, y: y, width: hitW, height: hitH)
  }
}

final class QuickHostingView: NSHostingView<QuickView> {
  weak var model: QuickAccessModel?

  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

  override func hitTest(_ point: NSPoint) -> NSView? {
    if let model, model.isCollapsed {
      let local = convert(point, from: superview)
      let hit = model.collapsedHitRect(in: bounds, isFlipped: isFlipped)
      guard hit.contains(local) else { return nil }
    }
    return super.hitTest(point)
  }
}

struct QuickView: View {
  @ObservedObject var model: QuickAccessModel
  let perform: (String) -> Void
  @Environment(\.accessibilityReduceMotion) private var reduce
  @Environment(\.accessibilityReduceTransparency) private var solid
  @State private var stackHovered = false

  init(model: QuickAccessModel, perform: @escaping (String) -> Void) {
    self.model = model
    self.perform = perform
  }

  // Backward-compatible single-card initializer for unit tests and UI review scripts.
  init(
    safe: SafeImage, title: String, perform: @escaping (String) -> Void,
    hover: @escaping (Bool) -> Void
  ) {
    let single = QuickAccessModel()
    single.items = [QuickItem(safe: safe, layers: safe.stampLayers, screen: nil)]
    single.onAction = { _, action in perform(action) }
    single.onHoverChanged = hover
    self.model = single
    self.perform = perform
  }

  var thumbnail: PreviewThumbnail {
    if let top = model.items.first {
      return PreviewThumbnail(safe: top.safe, open: { perform("edit") })
    }
    let fallback = try! SafeImage(
      source: Raster(2, 2).image(), crop: CGRect(x: 0, y: 0, width: 2, height: 2), scale: 1,
      marks: [])
    return PreviewThumbnail(safe: fallback, open: { perform("edit") })
  }

  private var stackAlignment: Alignment {
    switch model.corner {
    case 0: return .topLeading
    case 1: return .topTrailing
    case 2: return .bottomLeading
    default: return .bottomTrailing
    }
  }

  private var slideDistance: CGFloat {
    let count = max(1, model.items.count)
    return CGFloat(count) * (QuickAccessModel.cardHeight + QuickAccessModel.cardSpacing) + 40
  }

  var body: some View {
    let bottomEdge = model.isBottomCorner
    ZStack(alignment: stackAlignment) {
      // Main stacked cards + edge collapse handle.
      VStack(alignment: model.isLeftCorner ? .leading : .trailing, spacing: 6) {
        if !bottomEdge {
          collapseHandleRow
        }
        VStack(spacing: QuickAccessModel.cardSpacing) {
          ForEach(model.items) { item in
            QuickCardView(item: item) { action in
              model.onAction?(item.id, action)
            }
            .transition(
              reduce
                ? .opacity
                : .asymmetric(
                  insertion: .move(edge: bottomEdge ? .bottom : .top)
                    .combined(with: .scale(scale: 0.90))
                    .combined(with: .opacity),
                  removal: .scale(scale: 0.88).combined(with: .opacity)))
          }
        }
        if bottomEdge {
          collapseHandleRow
        }
      }
      .padding(.horizontal, QuickAccessModel.outerPadding)
      .padding(.top, bottomEdge ? QuickAccessModel.outerPadding : 4)
      .padding(.bottom, bottomEdge ? 4 : QuickAccessModel.outerPadding)
      .offset(
        y: model.isCollapsed
          ? (bottomEdge ? slideDistance : -slideDistance)
          : model.dragTranslation
      )
      .opacity(model.isCollapsed ? 0 : 1)
      .allowsHitTesting(!model.isCollapsed)

      // Edge peek tab shown while temporarily hidden.
      if model.isCollapsed && !model.items.isEmpty {
        QuickPeekTab(count: model.items.count, bottomEdge: bottomEdge, solid: solid) {
          model.setCollapsed(false)
        }
        .padding(.horizontal, QuickAccessModel.outerPadding)
        .transition(
          reduce
            ? .opacity
            : .move(edge: bottomEdge ? .bottom : .top).combined(with: .opacity))
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: stackAlignment)
    .onHover { hovering in
      stackHovered = hovering
      model.onHoverChanged?(hovering)
    }
  }

  private var collapseHandleRow: some View {
    let bottomEdge = model.isBottomCorner
    return HStack(spacing: 6) {
      Button {
        model.setCollapsed(true)
      } label: {
        Capsule()
          .fill(Color.white.opacity(stackHovered ? 0.82 : 0.48))
          .frame(width: 44, height: 4.5)
          .padding(.horizontal, 12)
          .padding(.vertical, 5)
          .background(
            Capsule()
              .fill(Color.black.opacity(stackHovered ? 0.42 : 0.24))
              .overlay(Capsule().strokeBorder(Color.white.opacity(0.22), lineWidth: 0.75))
          )
      }
      .buttonStyle(.plain)
      .help(tr("临时隐藏悬浮预览（可向下拖拽收起）", "Temporarily hide overlays (click or drag to edge)"))
      .gesture(
        DragGesture(minimumDistance: 6)
          .onChanged { value in
            let dy = value.translation.height
            let directed = bottomEdge ? max(0, dy) : min(0, dy)
            model.dragTranslation = directed * 0.75
          }
          .onEnded { value in
            let dy = value.translation.height
            let threshold: CGFloat = 22
            if (bottomEdge && dy > threshold) || (!bottomEdge && dy < -threshold) {
              model.setCollapsed(true)
            } else {
              withAnimation(.spring(response: 0.25, dampingFraction: 0.82)) {
                model.dragTranslation = 0
              }
            }
          }
      )

      if model.items.count > 1 && stackHovered {
        Button {
          if let first = model.items.first {
            model.onAction?(first.id, "closeAll")
          }
        } label: {
          Text(tr("全部关闭", "Close All"))
            .font(.system(size: 10.5, weight: .medium))
            .foregroundStyle(.white.opacity(0.92))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(
              Capsule()
                .fill(Color.black.opacity(0.55))
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.20), lineWidth: 0.75))
            )
        }
        .buttonStyle(.plain)
        .transition(.opacity)
      }
    }
    .frame(width: QuickAccessModel.cardWidth, height: QuickAccessModel.handleAreaHeight)
  }
}

private struct QuickPeekTab: View {
  let count: Int
  let bottomEdge: Bool
  let solid: Bool
  let restore: () -> Void
  @State private var hovered = false

  var body: some View {
    let corners: UnevenRoundedRectangle =
      bottomEdge
      ? UnevenRoundedRectangle(topLeadingRadius: 11, bottomLeadingRadius: 2, bottomTrailingRadius: 2, topTrailingRadius: 11)
      : UnevenRoundedRectangle(topLeadingRadius: 2, bottomLeadingRadius: 11, bottomTrailingRadius: 11, topTrailingRadius: 2)

    Button(action: restore) {
      HStack(spacing: 7) {
        Capsule()
          .fill(Color.primary.opacity(hovered ? 0.85 : 0.62))
          .frame(width: 34, height: 4)
        if count > 1 {
          Text("\(count)")
            .font(.system(size: 10.5, weight: .semibold, design: .rounded))
            .monospacedDigit()
            .foregroundStyle(.secondary)
        }
      }
      .frame(width: QuickAccessModel.peekSize.width, height: QuickAccessModel.peekSize.height)
      .background {
        if solid {
          corners.fill(Color(nsColor: .windowBackgroundColor))
        } else {
          corners.fill(.regularMaterial)
        }
      }
      .overlay(corners.strokeBorder(Color.white.opacity(0.35), lineWidth: 1))
      .shadow(color: .black.opacity(0.24), radius: 8, y: bottomEdge ? -2 : 2)
      .scaleEffect(hovered ? 1.03 : 1.0, anchor: bottomEdge ? .bottom : .top)
    }
    .buttonStyle(.plain)
    .onHover { hovering in
      withAnimation(.easeOut(duration: 0.14)) { hovered = hovering }
    }
    .gesture(
      DragGesture(minimumDistance: 8)
        .onEnded { value in
          let dy = value.translation.height
          if (bottomEdge && dy < -12) || (!bottomEdge && dy > 12) {
            restore()
          }
        }
    )
    .help(tr("点击恢复悬浮预览", "Click to restore overlays"))
  }
}

private struct QuickCardView: View {
  let item: QuickItem
  let onAction: (String) -> Void
  @Environment(\.accessibilityReduceMotion) private var reduce
  @State private var hovered = false

  private var aspect: CGFloat {
    let w = CGFloat(max(1, item.safe.image.width))
    let h = CGFloat(max(1, item.safe.image.height))
    return w / h
  }

  private var cardShape: RoundedRectangle {
    RoundedRectangle(cornerRadius: 13, style: .continuous)
  }

  @ViewBuilder
  private var thumbnailImage: some View {
    let img = Image(decorative: item.safe.image, scale: 2).resizable()
    if aspect >= 0.55 && aspect <= 2.6 {
      img.scaledToFill()
        .frame(width: QuickAccessModel.cardWidth, height: QuickAccessModel.cardHeight)
        .clipped()
    } else {
      img.scaledToFit()
        .frame(width: QuickAccessModel.cardWidth, height: QuickAccessModel.cardHeight)
        .background(Color(nsColor: stageNS))
    }
  }

  var body: some View {
    ZStack {
      thumbnailImage
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { onAction("edit") }
        .onDrag {
          item.video?.provider() ?? item.safe.provider()
        } preview: {
          thumbnailImage
            .clipShape(cardShape)
        }

      if let video = item.video, !hovered, item.flashMessage == nil {
        VStack {
          HStack {
            HStack(spacing: 4) {
              Image(systemName: video.isGIF ? "sparkles.tv" : "play.fill")
                .font(.system(size: 9, weight: .bold))
              Text(video.isGIF ? "GIF · \(timeLabel(video.duration))" : timeLabel(video.duration))
                .font(.system(size: 10, weight: .semibold, design: .rounded))
                .monospacedDigit()
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(Capsule().fill(Color.black.opacity(0.68)))
            Spacer()
          }
          Spacer()
        }
        .padding(7)
        .allowsHitTesting(false)
      }

      if let flash = item.flashMessage {
        ZStack {
          Color.black.opacity(0.66)
          VStack(spacing: 6) {
            switch item.flashKind {
            case .loading:
              ProgressView()
                .controlSize(.small)
                .colorScheme(.dark)
            case .success:
              Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(Color(.sRGB, red: 0.32, green: 0.88, blue: 0.52))
            case .error:
              Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(Color.orange)
            }
            Text(flash)
              .font(.system(size: 12, weight: .semibold))
              .foregroundStyle(.white)
          }
        }
        .allowsHitTesting(item.isBusy)
        .transition(.opacity)
      } else if hovered {
        ZStack {
          Color.black.opacity(0.46)
            .allowsHitTesting(false)

          // Center Copy & Save pills.
          VStack(spacing: 6) {
            QuickPillButton(title: tr("复制", "Copy")) { onAction("copy") }
            QuickPillButton(title: tr("保存", "Save")) { onAction("save") }
          }

          // Four corner icon buttons matching CleanShot layout.
          VStack {
            HStack {
              QuickCircleButton(icon: "xmark", title: tr("关闭", "Close")) {
                onAction("close")
              }
              Spacer()
              if item.video != nil {
                QuickCircleButton(icon: "scissors", title: tr("剪辑视频", "Edit Video")) {
                  onAction("edit")
                }
              } else {
                QuickCircleButton(icon: "pencil", title: tr("标注编辑", "Annotate")) {
                  onAction("edit")
                }
              }
            }
            Spacer()
            HStack {
              if let video = item.video {
                if !video.isGIF {
                  QuickCircleButton(icon: "sparkles.tv", title: tr("转为 GIF", "Convert to GIF")) {
                    onAction("gif")
                  }
                }
                Spacer()
                QuickCircleButton(icon: "play.fill", title: tr("播放预览", "Open Video")) {
                  onAction("openExternal")
                }
              } else {
                QuickCircleButton(icon: "pin.fill", title: tr("贴图", "Pin")) {
                  onAction("pin")
                }
                Spacer()
                QuickCircleButton(icon: "text.viewfinder", title: tr("识别文字", "Copy Text (OCR)")) {
                  onAction("ocr")
                }
              }
            }
          }
          .padding(8)
        }
        .transition(.opacity)
      }
    }
    .frame(width: QuickAccessModel.cardWidth, height: QuickAccessModel.cardHeight)
    .clipShape(cardShape)
    .overlay(
      cardShape.strokeBorder(Color.white.opacity(0.24), lineWidth: 1)
        .allowsHitTesting(false)
    )
    .shadow(color: .black.opacity(0.28), radius: 10, y: 4)
    .onHover { isOver in
      if reduce {
        hovered = isOver
      } else {
        withAnimation(.easeOut(duration: 0.14)) { hovered = isOver }
      }
    }
  }
}

private struct QuickPillButton: View {
  let title: String
  let action: () -> Void
  @State private var hovered = false

  var body: some View {
    Button(action: action) {
      Text(title)
        .font(.system(size: 12, weight: .semibold))
        .foregroundStyle(Color(white: 0.12))
        .frame(minWidth: 74, minHeight: 26)
        .padding(.horizontal, 12)
        .background(
          Capsule().fill(Color.white.opacity(hovered ? 1.0 : 0.90))
        )
        .shadow(color: .black.opacity(0.18), radius: 3, y: 1)
    }
    .buttonStyle(.plain)
    .onHover { hovered = $0 }
  }
}

private struct QuickCircleButton: View {
  let icon: String
  let title: String
  let action: () -> Void
  @State private var hovered = false

  var body: some View {
    Button(action: action) {
      Image(systemName: icon)
        .font(.system(size: 11, weight: .semibold))
        .foregroundStyle(Color(white: 0.12))
        .frame(width: 24, height: 24)
        .background(
          Circle().fill(Color.white.opacity(hovered ? 1.0 : 0.88))
        )
        .shadow(color: .black.opacity(0.18), radius: 2, y: 1)
    }
    .buttonStyle(.plain)
    .help(title)
    .accessibilityLabel(title)
    .onHover { hovered = $0 }
  }
}
