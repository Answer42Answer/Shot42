import SwiftUI

/// A continuous paper strip with controls over the actual joins. All chrome
/// is outside the renderer. Uncertain joins keep both complete edges.
struct JoinBoard: View {
  let plan: PhotoJoin
  let focus: Int?
  let open: (Int) -> Void
  private var horizontal: Bool { plan.horizontal }
  var body: some View {
    GeometryReader { geo in
      let cross = horizontal ? geo.size.height : geo.size.width
      ScrollViewReader { proxy in
        ScrollView(horizontal ? .horizontal : .vertical) {
          let layout =
            horizontal ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
          layout {
            ForEach(plan.order.indices, id: \.self) { i in
              let area = plan.region(i)
              let length =
                horizontal ? cross * area.width / area.height : cross * area.height / area.width
              if let cg = plan.input[plan.order[i]].cropping(to: area) {
                Image(decorative: cg, scale: 1).resizable()
                  .frame(width: horizontal ? length : cross, height: horizontal ? cross : length)
                  .overlay(alignment: horizontal ? .trailing : .bottom) {
                    if i < plan.seams.count {
                      seam(i)
                        .offset(x: horizontal ? 22 : 0, y: horizontal ? 0 : 22)
                    }
                  }
                  .zIndex(Double(plan.order.count - i))
              }
              if i < plan.seams.count {
                Color.clear.frame(width: horizontal ? 0 : cross, height: horizontal ? cross : 0).id(
                  "join-\(i)")
              }
            }
          }
        }
        .defaultScrollAnchor(.topLeading)
        .accessibilityIdentifier("join-board")
        .onAppear {
          guard let focus, plan.seams.indices.contains(focus) else { return }
          DispatchQueue.main.async {
            proxy.scrollTo("join-\(focus)", anchor: .center)
          }
        }
      }
    }
  }
  private func seam(_ i: Int) -> some View {
    let uncertain = !plan.seams[i].verified
    let ink = uncertain ? Color.orange : iris
    return Button {
      open(i)
    } label: {
      ZStack(alignment: horizontal ? .bottom : .trailing) {
        Rectangle().fill(ink).frame(width: horizontal ? 1.5 : nil, height: horizontal ? nil : 1.5)
          .shadow(color: .white, radius: 1)
        HStack(spacing: 4) {
          Image(systemName: horizontal ? "arrow.left.and.right" : "arrow.up.and.down")
          if !horizontal { Text(uncertain ? tr("待衔接", "Align") : "\(i+1) · \(i+2)") }
        }.font(.caption.bold()).foregroundStyle(.white)
          .padding(.horizontal, 10).frame(height: 32)
          .background(uncertain ? Color(red: 0.78, green: 0.35, blue: 0.03) : iris, in: Capsule())
          .overlay(Capsule().strokeBorder(.white.opacity(0.8)))
          .shadow(color: .black.opacity(0.22), radius: 4, y: 2)
          .padding(horizontal ? .bottom : .trailing, 10)
      }
      .frame(width: horizontal ? 44 : nil, height: horizontal ? nil : 44)
      .frame(maxWidth: horizontal ? nil : .infinity, maxHeight: horizontal ? .infinity : nil)
      .contentShape(Rectangle())
    }.buttonStyle(.plain)
      .accessibilityLabel(tr("衔接第 \(i+1) 与 \(i+2) 张", "Align images \(i+1) and \(i+2)"))
      .accessibilityIdentifier("seam-\(i)")
  }
}

struct EdgeEdit: Identifiable {
  let id = UUID()
  let index: Int
  let original: JoinSeam
  var value: JoinSeam
  init(_ index: Int, plan: PhotoJoin) {
    self.index = index
    original = plan.seams[index]
    value = original
  }
}

/// During a drag the join stays under the same point on screen. The source
/// image slides behind a clip. Translation is measured in source pixels.
struct SeamWorkspace: View {
  let plan: PhotoJoin
  let edge: EdgeEdit
  let update: (JoinSeam) -> Void
  let dismiss: () -> Void
  let commit: (JoinSeam, Int?) -> Void
  @State private var before = true
  @State private var start: JoinSeam?
  @State private var dragging = false
  @State private var hideLine = false
  private var i: Int { edge.index }
  private var horizontal: Bool { plan.horizontal }
  var body: some View {
    VStack(spacing: 0) {
      GeometryReader { geo in
        ZStack {
          Color(uiColor: .secondarySystemBackground)
          let layout =
            horizontal ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
          layout {
            side(true, geo.size)
            side(false, geo.size)
          }
          if !hideLine {
            Rectangle().fill(iris.opacity(dragging ? 0.38 : 0.85))
              .frame(width: horizontal ? 1 : nil, height: horizontal ? nil : 1)
              .allowsHitTesting(false)
          }
        }.clipped()
      }
      VStack(spacing: 9) {
        HStack {
          Button(action: dismiss) { Image(systemName: "xmark").frame(width: 36, height: 38) }
            .accessibilityLabel(tr("取消", "Cancel"))
          Spacer()
          if i > 0 { step(i - 1, "chevron.left") }
          Text(
            horizontal
              ? tr("左右推图，对齐接缝", "Drag either image sideways")
              : tr("上下推图，对齐接缝", "Drag either image up or down")
          )
          .font(.subheadline.weight(.medium)).lineLimit(1).minimumScaleFactor(0.8)
          if i + 1 < plan.seams.count { step(i + 1, "chevron.right") }
          Spacer()
          Button {
            var approved = edge.value
            approved.verified = true
            commit(approved, nil)
          } label: {
            Image(systemName: "checkmark").frame(width: 38, height: 38)
              .foregroundStyle(.white).background(iris, in: Circle())
          }.accessibilityIdentifier("apply-edge").accessibilityLabel(tr("确认衔接", "Apply join"))
        }
        HStack(spacing: 6) {
          Picker(tr("调整图片", "Adjust image"), selection: $before) {
            Text(horizontal ? tr("左图", "Left") : tr("上图", "Top")).tag(true)
            Text(horizontal ? tr("右图", "Right") : tr("下图", "Bottom")).tag(false)
          }.pickerStyle(.segmented).frame(maxWidth: 148)
          Spacer()
          nudge(-1)
          Text("\(before ? edge.value.tail:edge.value.head) px").font(.caption.monospacedDigit())
            .frame(minWidth: 62).accessibilityIdentifier("edge-inset")
          nudge(1)
        }
        HStack {
          Button(tr("保留两张原边", "Keep both edges")) { update(JoinSeam(verified: true)) }
          Spacer()
          Button {
            hideLine.toggle()
          } label: {
            Image(systemName: hideLine ? "eye.slash" : "eye").frame(width: 36, height: 30)
          }
          .accessibilityLabel(tr("显示或隐藏参考线", "Toggle guide"))
          Spacer()
          Button(tr("重置此处", "Reset join")) { update(edge.original) }
        }.font(.footnote)
      }.padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 3)
    }
  }
  private func step(_ target: Int, _ symbol: String) -> some View {
    Button {
      commit(edge.value, target)
    } label: {
      Image(systemName: symbol).frame(width: 34, height: 40)
    }.accessibilityLabel(target < i ? tr("上一处", "Previous join") : tr("下一处", "Next join"))
  }
  private func nudge(_ delta: Int) -> some View {
    Button {
      let direction = before ? delta : -delta
      update(plan.pushed(edge.value, at: i, before: before, pixels: direction))
    } label: {
      Image(systemName: delta < 0 ? "minus" : "plus").frame(width: 36, height: 38)
        .background(Color.secondary.opacity(0.1), in: Circle())
    }.accessibilityIdentifier(delta < 0 ? "edge-minus" : "edge-plus")
  }
  private func side(_ first: Bool, _ size: CGSize) -> some View {
    let idx = first ? i : i + 1
    let image = plan.input[plan.order[idx]]
    let original = plan.region(idx)
    let ratio =
      horizontal ? size.height / max(1, original.height) : size.width / max(1, original.width)
    let length = (horizontal ? size.width : size.height) / 2
    let fixed = first ? plan.head(idx) : plan.tail(idx)
    let amount = first ? edge.value.tail : edge.value.head
    // Only render the visible part. No full-image re-encoding while a finger is moving.
    let span = max(
      1, min(Int(ceil(length / max(0.001, ratio))), plan.axisLength(idx) - fixed - amount))
    let from = first ? plan.axisLength(idx) - amount - span : amount
    let rect =
      horizontal
      ? CGRect(x: from, y: 0, width: span, height: image.height)
      : CGRect(x: 0, y: from, width: image.width, height: span)
    let alignment: Alignment =
      horizontal ? (first ? .trailing : .leading) : (first ? .bottom : .top)
    return ZStack(alignment: alignment) {
      Color.clear
      if let cg = image.cropping(to: rect) {
        Image(decorative: cg, scale: 1).resizable()
          .frame(
            width: horizontal ? CGFloat(span) * ratio : size.width,
            height: horizontal ? size.height : CGFloat(span) * ratio)
      }
    }
    .frame(
      width: horizontal ? length : size.width, height: horizontal ? size.height : length,
      alignment: alignment
    )
    .clipped()
    .overlay(
      alignment: horizontal
        ? (first ? .topLeading : .topTrailing) : (first ? .topLeading : .bottomLeading)
    ) {
      if !dragging && !hideLine {
        Label("\(idx+1)", systemImage: horizontal ? "arrow.left.and.right" : "arrow.up.and.down")
          .font(.caption.bold()).padding(.horizontal, 10).padding(.vertical, 7)
          .background(.regularMaterial, in: Capsule()).padding(12).allowsHitTesting(false)
      }
    }
    .contentShape(Rectangle())
    .accessibilityElement(children: .ignore)
    .accessibilityIdentifier(first ? "edge-before" : "edge-after")
    .accessibilityLabel(tr("第 \(idx+1) 张", "Image \(idx+1)"))
    .gesture(
      DragGesture(minimumDistance: 0, coordinateSpace: .global)
        .onChanged { event in
          if start == nil {
            start = edge.value
            before = first
          }
          let delta = horizontal ? event.translation.width : event.translation.height
          if abs(delta) > 0.5 { dragging = true }
          if dragging {
            update(
              plan.pushed(
                start ?? edge.value, at: i, before: first,
                pixels: Int((delta / max(0.001, ratio)).rounded())))
          }
        }
        .onEnded { _ in
          start = nil
          dragging = false
        })
  }
}

struct OrderSheet: View {
  @Environment(\.dismiss) private var dismiss
  @State var plan: PhotoJoin
  let done: (PhotoJoin) -> Void
  var body: some View {
    NavigationStack {
      List {
        ForEach(plan.order, id: \.self) { item in
          HStack(spacing: 12) {
            Image(decorative: plan.input[item], scale: 1).resizable().scaledToFit()
              .frame(width: 66, height: 96)
            Text(tr("原第 \(item+1) 张", "Selection \(item+1)"))
          }
        }
        .onMove { offset, dest in
          var order = plan.order
          order.move(fromOffsets: offset, toOffset: dest)
          plan.reorder(order)
        }
      }
      .environment(\.editMode, .constant(.active))
      .navigationTitle(tr("调整顺序", "Reorder")).navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button(tr("取消", "Cancel")) { dismiss() } }
        ToolbarItem(placement: .confirmationAction) {
          Button(tr("应用", "Apply")) {
            done(plan)
            dismiss()
          }
        }
        ToolbarItem(placement: .bottomBar) {
          Button(tr("按选图顺序", "Use selection order")) { plan.reorder(Array(plan.input.indices)) }
        }
      }
    }
  }
}
