import SwiftUI
import UniformTypeIdentifiers

private enum EditorSheet: Identifiable {
  case order, stamp
  case send(Data)
  var id: Int {
    switch self {
    case .order: 0
    case .stamp: 1
    case .send: 2
    }
  }
}

private struct SavedEdits: Equatable {
  let mode: JoinMode
  let order: [Int]
  let seams: [JoinSeam]
  let marks: [Mark]
  let crop: CGRect?
  let stamp: Watermark
}

struct MobileEditor: View {
  let batch: PhotoBatch
  @State private var assembling = true
  @State private var edge: EdgeEdit?
  @State private var focus: Int?
  @State private var cleanup: PhotoCleanup?
  @State private var originalsRemoved = false
  @State private var lastSaved: SavedEdits?
  var didRemove: (Set<String>) -> Void = { _ in }
  @State private var changed = false
  @State private var previousPlans = [PhotoJoin]()
  @State private var nextPlans = [PhotoJoin]()
  let close: () -> Void
  @StateObject private var edit = Edits()
  @State private var plan: PhotoJoin?
  @State private var image: CGImage?
  @State private var busy = false
  @State private var sheet: EditorSheet?
  @State private var message: String?
  @State private var leaving = false
  @State private var revision = 0
  private var unlocked: Bool { edit.marks.isEmpty && edit.crop == nil }
  private var joining: Bool { batch.images.count > 1 && assembling }
  private var uncertain: Int { plan?.seams.filter { !$0.verified }.count ?? 0 }
  private var snapshot: SavedEdits? {
    guard let plan else { return nil }
    return SavedEdits(
      mode: plan.mode, order: plan.order, seams: plan.seams, marks: edit.marks, crop: edit.crop,
      stamp: edit.watermark)
  }
  private var needsConfirmation: Bool {
    if let lastSaved { return snapshot != lastSaved }
    return !unlocked || edit.watermark.enabled || changed
  }
  var body: some View {
    NavigationStack {
      VStack(spacing: 0) {
        if let plan, let active = edge {
          SeamWorkspace(
            plan: plan, edge: active, update: { edge?.value = $0 }
          ) { value, next in
            var changedPlan = plan
            changedPlan.seams[active.index] = value
            if let next {
              // Switching joins does not re-render the full photo for every swipe.
              if changedPlan.seams != plan.seams {
                remember(plan)
                self.plan = changedPlan
                image = nil
              }
              focus = next
              edge = EdgeEdit(next, plan: changedPlan)
            } else {
              edge = nil
              apply(changedPlan, at: active.index)
            }
          }.id(active.id)
        } else if joining, let plan {
          JoinBoard(plan: plan, focus: focus) { openEdge($0) }.id(revision)
            .background(Color(uiColor: .secondarySystemBackground))
          assemblyBar(plan)
        } else if let image {
          ImageStage(image: image, edits: edit).id(revision)
            .background(Color(uiColor: .secondarySystemBackground))
          if edit.textPoint == nil {
            controls
          } else {
            HStack {
              Spacer()
              Button(tr("完成", "Done")) { edit.finishText() }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("finish-label")
            }.padding(.horizontal, 16).padding(.vertical, 6)
          }
        } else if !busy {
          ContentUnavailableView(tr("无法合成图片", "Unable to combine images"), systemImage: "photo")
        } else {
          Color.clear
        }
      }
      .allowsHitTesting(!busy && !leaving)
      .accessibilityHidden(leaving)
      // The editor's top inset is the bottom of the navigation bar. Keep the
      // entire panel below the close button, including in compact landscape.
      .overlay(alignment: .topLeading) {
        if leaving {
          ZStack(alignment: .topLeading) {
            Color.clear.contentShape(Rectangle()).onTapGesture { leaving = false }
              .accessibilityHidden(true)
            discardPanel.padding(.leading, 14).padding(.top, 6)
          }
        }
      }
      .overlay { if busy { ProgressView().padding(20).background(.regularMaterial, in: Circle()) } }
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button {
            if edit.textPoint != nil {
              edit.finishText(cancel: true)
            } else if edge != nil {
              cancelEdge()
            } else if !needsConfirmation {
              close()
            } else {
              leaving.toggle()
            }
          } label: {
            Image(systemName: "xmark")
          }.accessibilityLabel(tr("关闭", "Close"))
            .accessibilityIdentifier("editor-close")
            .disabled(busy)
        }
        ToolbarItem(placement: .principal) {
          if let edge {
            Text(
              tr(
                "第 \(edge.index+1) 和 \(edge.index+2) 张",
                "Images \(edge.index+1) and \(edge.index+2)")
            ).font(.headline)
          } else if joining {
            Menu {
              ForEach(JoinMode.allCases) { mode in
                Button {
                  if mode != plan?.mode { build(mode) }
                } label: {
                  Label(mode.label, systemImage: mode.symbol)
                }
              }
              Button {
                sheet = .order
              } label: {
                Label(tr("调整顺序", "Reorder"), systemImage: "arrow.up.arrow.down")
              }
            } label: {
              HStack(spacing: 4) {
                Text((plan?.mode ?? batch.mode).label)
                Image(systemName: "chevron.down").font(.caption2)
              }.font(.subheadline.bold())
            }.disabled(!unlocked || busy || leaving)
          } else {
            VStack(spacing: 1) {
              Text(tr("编辑", "Edit")).font(.headline)
              if let image {
                let rect = edit.crop ?? CGRect(x: 0, y: 0, width: image.width, height: image.height)
                Text("\(Int(rect.width)) × \(Int(rect.height))")
                  .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
              }
            }
          }
        }
        ToolbarItemGroup(placement: .primaryAction) {
          if edit.textPoint == nil && edge == nil {
            Button {
              travel(false)
            } label: {
              Image(systemName: "arrow.uturn.backward")
            }
            .disabled(busy || leaving || (joining ? previousPlans.isEmpty : !edit.history.canUndo))
            .accessibilityLabel(tr("撤销", "Undo"))
            Button {
              travel(true)
            } label: {
              Image(systemName: "arrow.uturn.forward")
            }
            .disabled(busy || leaving || (joining ? nextPlans.isEmpty : !edit.history.canRedo))
            .accessibilityLabel(tr("重做", "Redo"))
          }
        }
      }
      .alert(
        tr("长截图已保存", "Long screenshot saved"),
        isPresented: Binding(
          get: { cleanup != nil }, set: { if !$0 { cleanup = nil } }
        ), presenting: cleanup
      ) { request in
        Button(tr("保留原图", "Keep originals"), role: .cancel) {}
        Button(
          tr("删除 \(request.originals.count) 张原图", "Delete \(request.originals.count) originals"),
          role: .destructive
        ) {
          removeOriginals(request)
        }
      } message: { request in
        Text(
          tr(
            "要从相册删除这次拼接用的 \(request.originals.count) 张原图吗？新长图会保留。",
            "Delete the \(request.originals.count) photos used for this stitch from your library? The new image will be kept."
          ))
      }
      .sheet(item: $sheet) { destination in
        switch destination {
        case .stamp: StampSheet(value: edit.watermark) { edit.watermark = $0 }
        case .order:
          if let plan {
            OrderSheet(plan: plan) { updated in
              if updated.order != plan.order {
                apply(updated, at: nil)
              }
            }
          }
        case .send(let data): ShareOutput(data: data)
        }
      }
      .notice($message)
    }
    .interactiveDismissDisabled()
    .onAppear { if plan == nil && !busy { build(batch.mode) } }
  }
  private var discardPanel: some View {
    VStack(spacing: 0) {
      Text(tr("放弃未保存的修改？", "Discard unsaved changes?"))
        .font(.subheadline.weight(.semibold)).padding(.vertical, 10)
        .accessibilityIdentifier("discard-title")
      Divider()
      Button(role: .destructive) {
        leaving = false
        close()
      } label: {
        Label(tr("放弃编辑", "Discard edits"), systemImage: "trash")
          .frame(maxWidth: .infinity, minHeight: 46).contentShape(Rectangle())
      }.accessibilityIdentifier("discard-edits")
      Divider()
      Button {
        leaving = false
      } label: {
        Text(tr("继续编辑", "Keep editing")).fontWeight(.medium)
          .frame(maxWidth: .infinity, minHeight: 46).contentShape(Rectangle())
      }.accessibilityIdentifier("keep-editing")
    }
    .frame(width: 208).fixedSize(horizontal: false, vertical: true).padding(.horizontal, 6)
    .glassRail()
    .accessibilityElement(children: .contain)
    .accessibilityAddTraits(.isModal)
    .accessibilityAction(.escape) { leaving = false }
  }
  @ViewBuilder private var controls: some View {
    VStack(spacing: 7) {
      if edit.cropping || edit.crop != nil {
        HStack {
          Text(
            edit.cropping
              ? tr("拖动框选保留范围", "Drag to select a crop")
              : tr("仅导出亮区", "Only the bright area is exported"))
          Button(tr("还原", "Reset")) {
            edit.cropping = false
            edit.crop = nil
          }
        }.font(.caption).padding(.top, 4)
      }
      if edit.tool == .mask {
        HStack(spacing: 12) {
          Circle().fill(iris).frame(
            width: min(32, edit.brushSize / 2), height: min(32, edit.brushSize / 2)
          )
          .frame(width: 34, height: 34)
          Text(tr("涂抹", "Brush")).font(.subheadline)
          Slider(value: $edit.brushSize, in: 10...76, step: 2)
            .accessibilityLabel(tr("笔刷大小", "Brush size")).accessibilityIdentifier("mask-size")
          Text("\(Int(edit.brushSize))").font(.subheadline.monospacedDigit())
        }.padding(.horizontal, 20)
        HStack {
          ForEach(Mode.allCases, id: \.rawValue) { mode in
            Button {
              edit.mode = mode
            } label: {
              VStack(spacing: 3) {
                Texture(mode: mode)
                Text(mode.label).font(.caption2)
              }.frame(maxWidth: .infinity, minHeight: 46).background(
                edit.mode == mode ? iris.opacity(0.14) : Color.clear, in: .rect(cornerRadius: 12))
            }
          }
        }.buttonStyle(.plain).padding(.horizontal, 14)
      } else if !edit.cropping && (edit.tool != .select || edit.selected != nil)
        && ((edit.selected?.tool ?? edit.tool) != .highlight || edit.selected != nil)
      {
        let activeTool = edit.selected?.tool ?? edit.tool
        HStack(spacing: 4) {
          if activeTool != .highlight {
            ForEach(edit.colors.indices, id: \.self) { i in
              Button {
                edit.color = i
                if let index = edit.selection, var m = edit.selected {
                  m.color = edit.colors[i]
                  edit.change(index, m)
                }
              } label: {
                Circle().fill(Color(uiColor: edit.colors[i])).frame(width: 22, height: 22)
                  .overlay(Circle().stroke(.gray.opacity(0.5))).padding(4)
                  .overlay(Circle().stroke(edit.color == i ? Color.primary : .clear))
              }.accessibilityLabel(tr("颜色", "Color") + " \(i+1)")
            }
          }
          if let mark = edit.selected {
            if mark.tool == .text {
              Button {
                if let image {
                  edit.startText(
                    at: mark.points[0], index: edit.selection, size: mark.fontSize,
                    bounds: CGRect(x: 0, y: 0, width: image.width, height: image.height))
                }
              } label: {
                Image(systemName: "pencil").frame(width: 40, height: 44)
              }
            }
            Button(role: .destructive, action: edit.remove) {
              Image(systemName: "trash").frame(width: 40, height: 44)
            }
          }
        }.padding(.vertical, 4)
      }
      ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: 1) {
          ForEach(
            [Tool.select, .mask, .arrow, .rect, .highlight, .text, .pen, .oval, .line, .number],
            id: \.self
          ) { tool in
            icon(
              tool == .select ? "hand.draw" : tool.symbol, tool.title,
              !edit.cropping && tool == edit.tool
            ) {
              edit.select(tool)
            }
          }
        }
      }.glassRail().padding(.horizontal, 10)
      actionBar {
        if batch.images.count > 1 {
          action(tr("拼接", "Join"), "rectangle.split.1x2", "return-joins") {
            if unlocked {
              edit.select(.select)
              assembling = true
            } else {
              message = tr(
                "为避免打码或标注错位，请先撤销标注并还原裁剪，再调整接缝。",
                "Undo annotations and reset cropping before moving seams to keep masks and labels aligned."
              )
            }
          }
        }
        action(tr("裁剪", "Crop"), "crop", "tool-crop", active: edit.cropping || edit.crop != nil) {
          edit.select(.select)
          edit.cropping = true
        }
        action(tr("水印", "Watermark"), "seal", "watermark", active: edit.watermark.enabled) {
          sheet = .stamp
        }
      }
    }.padding(.top, 6).padding(.bottom, 4).disabled(busy)
  }
  private func openEdge(_ i: Int) {
    guard let plan, !busy, plan.seams.indices.contains(i) else { return }
    focus = i
    edge = EdgeEdit(i, plan: plan)
  }
  private func assemblyBar(_ plan: PhotoJoin) -> some View {
    VStack(spacing: 8) {
      if uncertain > 0, let first = plan.seams.firstIndex(where: { !$0.verified }) {
        Button {
          openEdge(first)
        } label: {
          Label(
            tr("\(uncertain) 处待衔接 · 点击调整", "\(uncertain) joins need review · Tap to align"),
            systemImage: "exclamationmark.triangle"
          )
          .font(.subheadline.bold()).foregroundStyle(.orange)
        }.accessibilityIdentifier("unmatched")
      } else {
        Text(
          plan.sortedAutomatically
            ? tr("已按内容排序 · 轻点接缝微调", "Sorted by content · Tap a join to adjust")
            : tr("轻点图片之间的接缝，分别推图", "Tap a join to slide either image")
        )
        .font(.footnote).foregroundStyle(.secondary)
      }
      actionBar {
        action(tr("排序", "Order"), "arrow.up.arrow.down", "order") { sheet = .order }
        action(tr("接缝", "Joins"), "slider.horizontal.3", "seams") {
          openEdge(focus ?? plan.seams.firstIndex { !$0.verified } ?? 0)
        }
        action(tr("标注", "Edit"), "pencil.tip", "annotate") { beginAnnotations(plan) }
      }
    }.padding(.vertical, 8).disabled(busy)
  }
  private func actionBar<Editing: View>(@ViewBuilder editing: () -> Editing) -> some View {
    HStack(spacing: 10) {
      HStack(spacing: 0) { editing() }.frame(maxWidth: .infinity).glassRail()
      HStack(spacing: 0) {
        action(tr("复制", "Copy"), "doc.on.doc", "export-copy") { export(.copy) }
        #if !SHARE
          action(tr("分享", "Share"), "square.and.arrow.up", "export-share") { export(.share) }
        #endif
        action(tr("保存", "Save"), "square.and.arrow.down", "export-save", active: true) {
          export(.save)
        }
      }.frame(maxWidth: .infinity).glassRail().disabled(plan == nil || edit.cropping)
    }
    .buttonStyle(.plain).padding(.horizontal, 10)
  }
  private func action(
    _ title: String, _ symbol: String, _ id: String, active: Bool = false,
    run: @escaping () -> Void
  ) -> some View {
    Button(action: run) {
      VStack(spacing: 4) {
        Image(systemName: symbol).font(.system(size: 17, weight: .medium))
        Text(title).font(.caption2.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.72)
      }
      .frame(minWidth: 44, maxWidth: .infinity, minHeight: 52)
      .foregroundStyle(active ? Color.white : Color.primary)
      .background(active ? iris : Color.clear, in: .rect(cornerRadius: 22))
      .contentShape(Rectangle())
    }.accessibilityLabel(title).accessibilityIdentifier(id)
  }
  private func cancelEdge() {
    edge = nil
  }
  private func remember(_ plan: PhotoJoin) {
    previousPlans.append(plan)
    if previousPlans.count > 60 { previousPlans.removeFirst() }
    nextPlans = []
    changed = true
  }
  private func apply(_ updated: PhotoJoin, at i: Int?) {
    guard let plan, !busy else { return }
    if updated.order == plan.order && updated.seams == plan.seams {
      return
    }
    remember(plan)
    focus = i
    build(updated.mode, updated)
  }
  private func travel(_ redo: Bool) {
    guard !busy else { return }
    if !joining {
      edit.selection = nil
      edit.history.travel(redo: redo)
      return
    }
    guard let current = plan else { return }
    if redo, let future = nextPlans.popLast() {
      previousPlans.append(current)
      build(future.mode, future)
    } else if !redo, let before = previousPlans.popLast() {
      nextPlans.append(current)
      build(before.mode, before)
    }
  }
  private func icon(
    _ symbol: String, _ title: String, _ selected: Bool, action: @escaping () -> Void
  ) -> some View {
    Button(action: action) {
      Image(systemName: symbol).font(.system(size: 19, weight: .medium))
        .frame(width: 44, height: 44).background(selected ? iris : Color.clear, in: Circle())
        .foregroundStyle(selected ? Color.white : .primary).contentShape(Circle())
    }.buttonStyle(.plain).accessibilityLabel(title).accessibilityIdentifier("tool-" + symbol)
  }
  private func build(_ mode: JoinMode, _ updated: PhotoJoin? = nil) {
    guard !busy else { return }
    busy = true
    let images = batch.images
    Task {
      defer { busy = false }
      do {
        let result = try await Task.detached(priority: .userInitiated) {
          try updated ?? PhotoJoin(images, mode: mode)
        }.value
        if updated == nil {
          if let old = plan { remember(old) }
          focus = nil
        }
        plan = result
        image = images.count == 1 ? images.first : nil
        revision += 1
      } catch { message = error.localizedDescription }
    }
  }
  private func beginAnnotations(_ plan: PhotoJoin) {
    guard !busy else { return }
    if image != nil {
      assembling = false
      return
    }
    busy = true
    Task {
      defer { busy = false }
      do {
        image = try await Task.detached(priority: .userInitiated) { try plan.flattened() }.value
        assembling = false
      } catch { message = error.localizedDescription }
    }
  }
  private func removeOriginals(_ request: PhotoCleanup) {
    guard !busy, !originalsRemoved else { return }
    busy = true
    Task {
      defer { busy = false }
      do {
        if try await request.deleteConfirmed() {
          originalsRemoved = true
          didRemove(request.ids)
          message = tr("已删除本次原图，长截图已保留。", "Originals deleted. The long screenshot was kept.")
        }
      } catch {
        message = tr(
          "长截图已保存，未能删除原图。", "Your long screenshot was saved. Could not delete the originals.")
      }
    }
  }
  private enum Target { case save, copy, share }
  private func export(_ target: Target) {
    guard let plan, !busy else { return }
    let savedState = snapshot
    let rendered = image
    busy = true
    let marks = edit.marks
    let crop = edit.crop
    let stamp = edit.watermark
    Task {
      defer { busy = false }
      do {
        let png = try await Task.detached(priority: .userInitiated) {
          let image = try rendered ?? plan.flattened()
          let rect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
          let safe =
            try marks.isEmpty ? image : Raster.render(image, crop: rect, scale: 1, marks: marks)
          guard let part = safe.cropping(to: crop ?? rect) else { throw ShotError.render }
          return try Raster.png(stamp.apply(part))
        }.value
        switch target {
        case .share: sheet = .send(png)
        case .copy:
          UIPasteboard.general.setData(png, forPasteboardType: UTType.png.identifier)
          message = tr("已复制", "Copied")
        case .save:
          let savedID = try await ImageExport.save(png)
          lastSaved = savedState
          if !originalsRemoved,
            let request = PhotoCleanup(batch: batch, mode: plan.mode, savedID: savedID)
          {
            cleanup = request
          } else {
            message = tr("已另存到相册", "Saved as a new photo")
          }
        }
      } catch { message = error.localizedDescription }
    }
  }
}

private struct Texture: View {
  let mode: Mode
  var body: some View {
    Group {
      if let raster = try? Raster(86, 48), let img = patch(raster) {
        Image(decorative: img, scale: 2).resizable().frame(width: 43, height: 24).clipShape(
          .rect(cornerRadius: 7))
      }
    }
  }
  private func patch(_ r: Raster) -> CGImage? {
    var m = Mask()
    m.mode = mode
    m.step = 10
    m.seed = 42
    m.palette = .graphite
    do {
      try r.cover(CGRect(x: 0, y: 0, width: r.w, height: r.h), m)
      return try r.image()
    } catch { return nil }
  }
}

private struct StampSheet: View {
  @Environment(\.dismiss) private var dismiss
  @State var value: Watermark
  let done: (Watermark) -> Void
  var body: some View {
    NavigationStack {
      Form { WatermarkForm(value: $value) }
        .navigationTitle(tr("水印", "Watermark")).navigationBarTitleDisplayMode(.inline)
        .toolbar {
          ToolbarItem(placement: .cancellationAction) { Button(tr("取消", "Cancel")) { dismiss() } }
          ToolbarItem(placement: .confirmationAction) {
            Button(tr("应用", "Apply")) {
              done(value)
              dismiss()
            }.disabled(value.enabled && !value.valid)
          }
        }
    }
  }
}

// Keep the source pieces editable. Allocate a full-size bitmap only to
// annotate or export, never while changing a join or undoing a move.
extension PhotoJoin {
  fileprivate func flattened() throws -> CGImage {
    #if SHARE
      return try render(maxPixels: 9_000_000)
    #else
      return try render()
    #endif
  }
}
