import SwiftUI
import UniformTypeIdentifiers

#if os(iOS)
  import PhotosUI
#endif

struct WatermarkForm: View {
  @Binding var value: Watermark
  @State private var presets = Watermark.presets
  @State private var name = ""
  @State private var importing = false
  @State private var failed = false
  #if os(iOS)
    @State private var photo: PhotosPickerItem?
  #endif
  #if os(iOS)
    private var layout: Binding<Int> {
      Binding(
        get: {
          if !value.tiled { return 0 }
          if value.angle == 0 { return 1 }
          return abs(value.angle) == 90 ? 3 : 2
        },
        set: { mode in
          value.tiled = mode != 0
          if value.tiled { value.angle = mode == 1 ? 0 : mode == 3 ? -90 : -30 }
        })
    }
  #endif
  private var preview: some View {
    GeometryReader { geo in
      ZStack {
        LinearGradient(
          colors: [Color(white: 0.74), Color(white: 0.32)], startPoint: .topLeading,
          endPoint: .bottomTrailing)
        Canvas { ctx, size in
          ctx.withCGContext { cg in
            try? value.draw(in: cg, bounds: CGRect(origin: .zero, size: size))
          }
        }
      }
      .clipShape(RoundedRectangle(cornerRadius: 14))
      .contentShape(Rectangle())
      .gesture(
        DragGesture(minimumDistance: 0).onChanged { event in
          guard !value.tiled else { return }
          value.x = min(1, max(0, event.location.x / geo.size.width))
          value.y = min(1, max(0, event.location.y / geo.size.height))
        }
      )
      .accessibilityLabel(
        value.tiled ? tr("铺满预览", "Tiled preview") : tr("拖动水印调整位置", "Drag to position the watermark")
      )
    }.frame(height: 154)
  }
  var body: some View {
    Group {
      Toggle(tr("添加水印", "Watermark"), isOn: $value.enabled)
      if value.enabled {
        #if os(iOS)
          Picker(tr("布局", "Layout"), selection: layout) {
            Text(tr("单个", "Single")).tag(0)
            Text(tr("平铺", "Tile")).tag(1)
            Text(tr("斜铺", "Diagonal")).tag(2)
            Text(tr("竖铺", "Vertical")).tag(3)
          }.pickerStyle(.segmented)
        #endif
        preview
        #if os(iOS)
          if value.tiled {
            slider(tr("角度", "Angle"), $value.angle, -90...90)
            slider(tr("间距", "Spacing"), $value.spacing, 0...2)
          }
        #endif
        Picker(tr("内容", "Content"), selection: $value.usesLogo) {
          Text(tr("文字", "Text")).tag(false)
          Text("Logo").tag(true)
        }.pickerStyle(.segmented)
        if value.usesLogo {
          #if os(iOS)
            PhotosPicker(selection: $photo, matching: .images) {
              Label(tr("从相册选取", "Choose from Photos"), systemImage: "photo")
            }
            .onChange(of: photo) { _, item in
              Task {
                do {
                  if let data = try await item?.loadTransferable(type: Data.self) {
                    try setLogo(data)
                  }
                } catch { failed = true }
              }
            }
          #endif
          Button(tr("选择图片文件…", "Choose image file…")) { importing = true }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.png, .jpeg, .heic]) {
              result in
              do {
                let url = try result.get()
                let access = url.startAccessingSecurityScopedResource()
                defer { if access { url.stopAccessingSecurityScopedResource() } }
                try setLogo(Data(contentsOf: url, options: .mappedIfSafe))
              } catch { failed = true }
            }
        } else {
          TextField(tr("水印文字", "Watermark text"), text: $value.text)
            .onChange(of: value.text) { _, v in value.text = String(v.prefix(100)) }
          Picker(tr("字体", "Font"), selection: $value.style) {
            Text(tr("系统", "System")).tag(0)
            Text(tr("等宽", "Mono")).tag(1)
            Text("Georgia").tag(2)
          }
          HStack {
            ForEach(Watermark.colors.indices, id: \.self) { i in
              Button {
                value.color = i
              } label: {
                Circle().fill(Color(cgColor: Watermark.colors[i].cgColor))
                  .frame(width: 23, height: 23)
                  .overlay(Circle().stroke(.gray.opacity(0.6))).padding(4)
                  .overlay(
                    Circle().stroke(value.color == i ? Color.accentColor : .clear, lineWidth: 2))
              }.buttonStyle(.plain).accessibilityLabel(tr("颜色", "Color") + " \(i+1)")
            }
          }
        }
        #if os(macOS)
          Toggle(tr("平铺", "Tile"), isOn: $value.tiled)
          if value.tiled {
            slider(tr("角度", "Angle"), $value.angle, -90...90)
            slider(tr("间距", "Spacing"), $value.spacing, 0...2)
          }
        #endif
        if !value.tiled {
          HStack {
            ForEach(0..<5, id: \.self) { i in
              let positions: [(Double, Double)] = [(0, 0), (1, 0), (0.5, 0.5), (0, 1), (1, 1)]
              Button {
                (value.x, value.y) = positions[i]
              } label: {
                Image(
                  systemName: [
                    "arrow.up.left", "arrow.up.right", "scope", "arrow.down.left",
                    "arrow.down.right",
                  ][i]
                )
                .frame(maxWidth: .infinity, minHeight: 27)
              }.buttonStyle(.bordered)
            }
          }
        }
        slider(tr("大小", "Size"), $value.fraction, 0.06...(value.tiled ? 0.32 : 0.8))
        slider(tr("不透明度", "Opacity"), $value.opacity, 0.05...1)
        HStack {
          TextField(tr("预设名称", "Preset name"), text: $name)
          Button(tr("存为预设", "Save preset")) {
            let key = name.trimmingCharacters(in: .whitespaces)
            var list = presets.filter { $0.name != key }
            list.append(.init(id: UUID(), name: key, value: value))
            update(list)
            name = ""
          }.disabled(!value.valid || name.trimmingCharacters(in: .whitespaces).isEmpty)
        }
      }
      if !presets.isEmpty {
        HStack {
          Menu(tr("应用预设", "Apply preset")) {
            ForEach(presets) { preset in Button(preset.name) { value = preset.value } }
          }
          Menu(tr("移除预设", "Remove preset")) {
            ForEach(presets) { preset in
              Button(preset.name, role: .destructive) {
                update(presets.filter { $0.id != preset.id })
              }
            }
          }
        }
      }
      if failed {
        Text(tr("水印读写失败，请重试。", "Could not read or save the watermark.")).foregroundStyle(.red)
      }
    }
  }
  private func update(_ list: [Watermark.Preset]) {
    do {
      try Watermark.store(list, as: "presets")
      presets = list
      failed = false
    } catch { failed = true }
  }
  private func setLogo(_ data: Data) throws {
    value.logo = try Raster.png(PhotoDecoder.image(data, maxSide: 1024))
    failed = false
  }
  private func slider(_ label: String, _ binding: Binding<Double>, _ range: ClosedRange<Double>)
    -> some View
  {
    HStack {
      Text(label).fixedSize()
      Slider(value: binding, in: range).accessibilityLabel(label)
    }
  }
}

struct WatermarkSettings: View {
  @State private var value = Watermark.current
  @State private var failed = false
  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      WatermarkForm(value: $value)
      Button(tr("保存为默认设置", "Save as default")) {
        do {
          try Watermark.store(value, as: "default")
          failed = false
        } catch { failed = true }
      }.buttonStyle(.borderedProminent).disabled(value.enabled && !value.valid)
      if failed { Text(tr("保存失败", "Save failed")).foregroundStyle(.red) }
    }
  }
}
