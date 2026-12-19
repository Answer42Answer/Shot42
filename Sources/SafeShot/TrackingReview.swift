import AVFoundation
import SwiftUI

// Only this explicit review sheet can see the uncertain interval without its
// temporary cover. Keep other masks in the composition and never use it for export.
struct TrackingReview: View {
  let model: StudioModel
  let gap: TrackingGap
  @Environment(\.dismiss) private var dismiss
  @State private var generator: AVAssetImageGenerator?
  @State private var image: CGImage?
  @State private var error = ""
  @State private var tool = ShieldTool.fixed
  @State private var patch: FilmMask?
  @State private var position = 0.0
  @State private var loadedPosition: Double?
  @State private var confirmClear = false

  private var lastTime: Double { max(0, gap.source.length - 0.001) }

  private var ready: Bool { loadedPosition == position && image != nil }
  private var step: Double { 1.0 / Double(model.take.fps) }

  private func timestamp(_ time: Double) -> String {
    let ms = Int((time * 1000).rounded())
    return timeLabel(Double(ms / 1000)) + String(format: ".%03d", ms % 1000)
  }

  var body: some View {
    VStack(spacing: 14) {
      HStack {
        VStack(alignment: .leading, spacing: 3) {
          Text(tr("复核追踪范围", "Review tracking")).font(.headline)
          Text(tr("\(timestamp(gap.start)) – \(timestamp(gap.end)) · 仅此处显示待确认的画面", "\(timestamp(gap.start)) – \(timestamp(gap.end)) · Unverified content is visible only here"))
            .foregroundStyle(.secondary).font(.callout)
        }
        Spacer()
        Picker(tr("处理方式", "Repair mode"), selection: $tool) {
          Text(tr("固定补码", "Fixed patch")).tag(ShieldTool.fixed)
          Text(tr("重新追踪", "Track again")).tag(ShieldTool.follow)
        }.labelsHidden().pickerStyle(.segmented).fixedSize()
          .onChange(of: tool) { _, _ in patch = nil }
      }
      ZStack {
        Color.primary.opacity(0.05)
        if let image {
          Image(decorative: image, scale: 1).resizable().scaledToFit()
            .overlay {
              MaskDrawing(tool: tool, masks: patch.map { [$0] } ?? []) { patch = $0 }
                .allowsHitTesting(ready)
            }
        } else if !error.isEmpty {
          Text(error).foregroundStyle(.secondary)
        } else {
          ProgressView().controlSize(.small)
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .clipShape(RoundedRectangle(cornerRadius: 10))
      .task {
        do {
          let mix = try await model.reviewMix(for: gap)
          let reader = AVAssetImageGenerator(asset: mix.composition)
          reader.videoComposition = mix.video
          reader.maximumSize = CGSize(width: 1600, height: 1100)
          reader.requestedTimeToleranceBefore = .zero
          reader.requestedTimeToleranceAfter = .zero
          generator = reader
        } catch { self.error = tr("无法读取此段，原有打码已保留。", "Cannot read this range. Existing masks kept.") }
      }
      if let generator {
        HStack {
          Text(timestamp(gap.start + position)).monospacedDigit()
          Button {
            position = max(0, position - step)
          } label: {
            Image(systemName: "backward.frame")
          }.disabled(position <= 0).keyboardShortcut(.leftArrow, modifiers: [])
            .accessibilityLabel(tr("向前一帧", "Previous frame"))
          Slider(value: $position, in: 0...max(0.001, lastTime))
            .disabled(lastTime == 0)
            .accessibilityLabel(tr("复核画面位置", "Review position"))
          Button {
            position = min(lastTime, position + step)
          } label: {
            Image(systemName: "forward.frame")
          }.disabled(position >= lastTime).keyboardShortcut(.rightArrow, modifiers: [])
            .accessibilityLabel(tr("向后一帧", "Next frame"))
        }.onChange(of: position) { _, _ in
          if tool == .follow { patch = nil }
        }.task(id: position) {
          loadedPosition = nil
          error = ""
          do {
            let frame = try await generator.image(at: filmTime(min(position, lastTime)))
            try Task.checkCancellation()
            image = frame.image
            loadedPosition = position
          } catch {
            if !Task.isCancelled {
              image = nil
              self.error = tr("无法读取此帧，请移动时间滑块。", "Cannot read this frame. Move the playhead.")
            }
          }
        }
      }
      Text(tool == .follow ? tr("移到目标清晰的一帧再框选。从这里追踪到本段末尾，前面仍保留遮挡。", "Find a clear frame and select the target. Tracking continues to the end of this range. Earlier frames stay masked.") : tr("拖动滑块检查整段，框选覆盖目标移动范围的区域。", "Scrub through this range and cover the entire path of the target."))
        .font(.callout).foregroundStyle(.secondary)
      HStack {
        Button(tr("此段无目标…", "Target absent…")) { confirmClear = true }.disabled(!ready)
          .confirmationDialog(tr("确认这一整段都不含需要遮挡的目标？", "Are you sure the entire range contains no sensitive target?"), isPresented: $confirmClear) {
            Button(tr("确认，移除此段的追踪遮挡", "Remove tracking mask for this range"), role: .destructive) { apply(nil) }
            Button(tr("取消", "Cancel"), role: .cancel) {}
          } message: {
            Text(tr("这会在预览和导出中显示该段画面，其他打码保持不变。", "This range will be visible in previews and exports. Other masks are unchanged."))
          }
        Spacer()
        Button(tr("取消", "Cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
        Button(tool == .follow ? tr("重新追踪", "Track again") : tr("应用补码", "Apply patch")) {
          if let patch { apply(patch) }
        }.disabled(patch == nil || !ready).keyboardShortcut(.defaultAction)
      }
    }.padding(20).frame(width: 680, height: 490)
  }

  private func apply(_ mask: FilmMask?) {
    dismiss()
    model.repair(gap, mask: mask, from: mask?.follows == true ? position : 0)
  }
}
