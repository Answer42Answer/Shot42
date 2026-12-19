import Photos
import PhotosUI
import SwiftUI

@main
struct Shot42App: App {
  @AppStorage(Language.key) private var language = "zh-Hans"
  @AppStorage("interfaceTheme") private var theme = "system"
  var body: some Scene {
    WindowGroup {
      #if DEBUG
        if CommandLine.arguments.contains("--shot42-check") {
          CheckScreen().shotTheme(theme, language)
        } else {
          Album().shotTheme(theme, language)
        }
      #else
        Album().shotTheme(theme, language)
      #endif
    }
  }
}

struct Album: View {
  @AppStorage(Language.key) private var language = "zh-Hans"
  @AppStorage("interfaceTheme") private var theme = "system"
  @State private var settings = false
  @State private var shots = false
  @State private var items: [AlbumItem] = []
  @Environment(\.scenePhase) private var phase
  @State private var access = PHPhotoLibrary.authorizationStatus(for: .readWrite)
  @State private var thumbnails = AlbumThumbnails()
  private let limit = 40
  private var authorized: Bool { access == .authorized || access == .limited }
  // Keep any system-picker selection intact if access changes mid-import.
  private var hasPickerItems: Bool {
    items.contains {
      if case .system = $0 { return true }
      return false
    }
  }
  private var picked: Binding<[PhotosPickerItem]> {
    Binding(
      get: {
        items.compactMap {
          if case .system(let value) = $0 { return value }
          return nil
        }
      },
      set: { items = $0.map(AlbumItem.system) })
  }
  @State private var batch: PhotoBatch?
  @State private var loading = false
  @State private var message: String?
  @State private var loadTask: Task<Void, Never>?
  var body: some View {
    NavigationStack {
      VStack(spacing: 0) {
        Picker(tr("相册", "Album"), selection: $shots) {
          Text(tr("最近项目", "Recents")).tag(false)
          Text(tr("屏幕快照", "Screenshots")).tag(true)
        }.pickerStyle(.segmented).padding(.horizontal, 16).padding(.vertical, 9)
          .disabled(loading)
        if access == .notDetermined {
          ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if authorized && !hasPickerItems {
          SwipeAlbum(items: $items, shots: shots, limit: limit, thumbnails: thumbnails)
            .allowsHitTesting(!loading)
        } else {
          // An inline picker has no system Done button to commit a deferred selection.
          PhotosPicker(
            selection: picked, maxSelectionCount: limit, selectionBehavior: .continuousAndOrdered,
            matching: shots ? .screenshots : .images, preferredItemEncoding: .current,
            photoLibrary: .shared()
          ) { EmptyView() }
          .photosPickerStyle(.inline)
          .photosPickerDisabledCapabilities([.search, .selectionActions])
          .photosPickerAccessoryVisibility(.hidden, edges: [.top, .bottom])
          .id(shots)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .disabled(loading)
        }
        if !items.isEmpty { selectionTray }
      }
      .navigationTitle(
        items.isEmpty ? "Shot42" : tr("已选 \(items.count) 张", "\(items.count) selected")
      )
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .topBarLeading) {
          Button {
            settings = true
          } label: {
            Image(systemName: "gearshape")
          }
          .disabled(loading)
          .accessibilityLabel(tr("设置", "Settings")).accessibilityIdentifier("settings")
        }
        if !items.isEmpty {
          ToolbarItem(placement: .topBarTrailing) {
            Button(tr("清空", "Clear")) { items = [] }
              .disabled(loading)
              .accessibilityIdentifier("album-clear")
          }
        }
      }
      .overlay {
        if loading {
          VStack {
            ProgressView()
            Button(tr("取消", "Cancel")) { loadTask?.cancel() }
          }
          .padding(22).background(.regularMaterial, in: .rect(cornerRadius: 22))
        }
      }
    }
    .task(id: phase) {
      guard phase == .active else { return }
      let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
      if status == .notDetermined {
        access = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
      } else {
        access = status
      }
      if !authorized {
        thumbnails.removeAllObjects()
        items.removeAll {
          if case .asset = $0 { return true }
          return false
        }
      }
    }
    .sheet(isPresented: $settings) {
      NavigationStack { MobileSettings() }.shotTheme(theme, language)
    }
    .fullScreenCover(item: $batch) { value in
      MobileEditor(
        batch: value,
        didRemove: { ids in
          items.removeAll { item in
            if case .asset(let asset) = item { return ids.contains(asset.localIdentifier) }
            return false
          }
          thumbnails.removeAllObjects()
        }, close: { batch = nil }
      ).shotTheme(theme, language)
    }
    .onOpenURL { url in
      guard url.isFileURL, !loading, batch == nil else { return }
      do {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        batch = PhotoBatch(
          images: [try PhotoDecoder.image(Data(contentsOf: url, options: .mappedIfSafe))],
          mode: .vertical)
      } catch { message = error.localizedDescription }
    }
    .notice($message)
  }
  private var selectionTray: some View {
    VStack(spacing: 6) {
      ScrollView(.horizontal, showsIndicators: false) {
        LazyHStack(spacing: 8) {
          ForEach(Array(items.enumerated()), id: \.element) { i, item in
            PhotoTile(item: item, index: i, thumbnails: thumbnails)
              .draggable("shot42/\(i)")
              .dropDestination(for: String.self) { payload, _ in
                guard let value = payload.first, value.hasPrefix("shot42/"),
                  let from = Int(value.dropFirst(7)), items.indices.contains(from),
                  items.indices.contains(i)
                else { return false }
                items.move(
                  fromOffsets: IndexSet(integer: from), toOffset: from < i ? i + 1 : i)
                return true
              }
              .onTapGesture { items.removeAll { $0 == item } }
          }
        }.padding(.horizontal, 16)
      }
      .frame(height: 66)
      JoinButtons(count: items.count, run: open)
    }.disabled(loading)
  }

  private func open(_ mode: JoinMode) {
    let selected = items
    guard !selected.isEmpty, !loading else { return }
    loading = true
    loadTask = Task {
      defer {
        loading = false
        loadTask = nil
      }
      do {
        var images = [CGImage]()
        for item in selected {
          try Task.checkCancellation()
          let data = try await item.data()
          let image = try await Task.detached(priority: .userInitiated) {
            try PhotoDecoder.image(
              data, maxSide: selected.count == 1 ? 16000 : 4096,
              maxPixels: min(32_000_000, 48_000_000 / selected.count))
          }.value
          images.append(image)
        }
        try Task.checkCancellation()
        let originals = selected.compactMap { item -> OriginalPhoto? in
          if case .asset(let asset) = item { return OriginalPhoto(asset) }
          return nil
        }
        batch = PhotoBatch(images: images, mode: mode, originals: originals)
      } catch { if !Task.isCancelled { message = error.localizedDescription } }
    }
  }
}
private struct PhotoTile: View {
  let item: AlbumItem
  let index: Int
  let thumbnails: AlbumThumbnails
  @State private var unavailable = false
  @State private var image: UIImage?
  var body: some View {
    ZStack(alignment: .bottomTrailing) {
      Group {
        if let image {
          Image(uiImage: image).resizable().scaledToFill()
        } else {
          Color.secondary.opacity(0.12).overlay {
            if unavailable {
              Image(systemName: "icloud.slash")
            } else {
              ProgressView().controlSize(.small)
            }
          }
        }
      }.frame(width: 49, height: 58).clipShape(.rect(cornerRadius: 9))
      Text("\(index+1)").font(.caption2.bold()).foregroundStyle(.white)
        .frame(width: 19, height: 19).background(iris, in: Circle()).padding(2)
    }
    .accessibilityElement(children: .ignore)
    .accessibilityIdentifier(image == nil ? "pending-\(index)" : "thumbnail-\(index)")
    .accessibilityLabel(
      tr("第 \(index+1) 张，轻点移除，拖动排序", "Image \(index+1). Tap to remove or drag to reorder.")
    )
    .task(id: item) {
      let preview = await item.thumbnail(thumbnails)
      if !Task.isCancelled {
        image = preview
        unavailable = preview == nil
      }
    }
  }
}

struct MobileSettings: View {
  @Environment(\.dismiss) var dismiss
  @AppStorage("interfaceTheme") private var theme = "system"
  @AppStorage(Language.key) private var language = "zh-Hans"
  var body: some View {
    Form {
      Section(tr("通用", "General")) {
        LanguagePicker()
        Picker(tr("外观", "Appearance"), selection: $theme) {
          Text(tr("跟随系统", "System")).tag("system")
          Text(tr("浅色", "Light")).tag("light")
          Text(tr("深色", "Dark")).tag("dark")
        }
      }
      Section {
        NavigationLink {
          Form { WatermarkSettings() }.navigationTitle(tr("水印", "Watermark"))
        } label: {
          Label(tr("水印", "Watermark"), systemImage: "seal")
        }
      } footer: {
        Text(
          tr(
            "所有编辑都在设备上进行。保存会新建图片，只有确认清理后才会删除原图。",
            "Editing stays on this device. Saving creates a new image. Originals are only deleted if you confirm."
          ))
      }
    }.navigationTitle(tr("设置", "Settings"))
      .toolbar {
        ToolbarItem(placement: .confirmationAction) {
          Button(tr("完成", "Done")) { dismiss() }.accessibilityIdentifier("settings-done")
        }
      }
  }
}
