import Photos
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct PhotoBatch: Identifiable {
  let id = UUID()
  let images: [CGImage]
  let mode: JoinMode
  var originals: [OriginalPhoto] = []
}
let iris = Color(red: 0.41, green: 0.29, blue: 0.90)
extension View {
  @ViewBuilder func glassRail() -> some View {
    if #available(iOS 26, *) {
      self.padding(5).glassEffect(.regular, in: .rect(cornerRadius: 28))
    } else {
      self.padding(5).background(.regularMaterial, in: .rect(cornerRadius: 28))
    }
  }
  @ViewBuilder func shotTheme(_ theme: String, _ language: String) -> some View {
    self.preferredColorScheme(theme == "dark" ? .dark : theme == "light" ? .light : nil)
      .environment(\.locale, Locale(identifier: language)).tint(iris)
  }
  func notice(_ message: Binding<String?>) -> some View {
    alert(
      "Shot42",
      isPresented: Binding(
        get: { message.wrappedValue != nil }, set: { if !$0 { message.wrappedValue = nil } })
    ) {
      Button(tr("好", "OK"), role: .cancel) {}
    } message: {
      Text(message.wrappedValue ?? "")
    }
  }
}

struct JoinButtons: View {
  let count: Int
  let run: (JoinMode) -> Void
  var body: some View {
    Group {
      if #available(iOS 26, *) {
        GlassEffectContainer(spacing: 5) {
          actions.buttonStyle(.glassProminent)
        }
      } else {
        actions.buttonStyle(.borderedProminent)
      }
    }
    .tint(iris)
    .buttonBorderShape(.roundedRectangle(radius: 20))
    .padding(.horizontal, 16).padding(.bottom, 6)
  }

  private var actions: some View {
    HStack(spacing: 10) {
      if count == 1 {
        Button {
          run(.vertical)
        } label: {
          Label(tr("编辑图片", "Edit image"), systemImage: "pencil.tip").font(.headline)
            .frame(maxWidth: .infinity, minHeight: 40)
        }
        .accessibilityIdentifier("edit-single")
      } else if count > 1 {
        ForEach(JoinMode.allCases) { mode in
          Button {
            run(mode)
          } label: {
            VStack(spacing: 6) {
              Image(systemName: mode.symbol).font(.title3.weight(.semibold))
              Text(mode.label).font(.subheadline.weight(.semibold))
                .lineLimit(1).minimumScaleFactor(0.75)
            }.frame(maxWidth: .infinity, minHeight: 54)
          }
          .accessibilityLabel(mode.label)
          .accessibilityIdentifier("join-" + mode.rawValue)
        }
      }
    }
  }
}

struct ShareOutput: UIViewControllerRepresentable {
  let data: Data
  func makeUIViewController(context: Context) -> UIActivityViewController {
    return UIActivityViewController(
      activityItems: [UIActivityItemProvider42(data: data)], applicationActivities: nil)
  }
  func updateUIViewController(_ u: UIActivityViewController, context: Context) {}
}

private final class UIActivityItemProvider42: NSObject, UIActivityItemSource {
  let data: Data
  init(data: Data) { self.data = data }
  func activityViewControllerPlaceholderItem(_ activityViewController: UIActivityViewController)
    -> Any
  { Data() }
  func activityViewController(
    _ activityViewController: UIActivityViewController,
    itemForActivityType activityType: UIActivity.ActivityType?
  ) -> Any? { data }
  func activityViewController(
    _ activityViewController: UIActivityViewController,
    dataTypeIdentifierForActivityType activityType: UIActivity.ActivityType?
  ) -> String { UTType.png.identifier }
}

struct OriginalPhoto {
  let id: String
  let modified: Date?
  init(_ asset: PHAsset) {
    id = asset.localIdentifier
    modified = asset.modificationDate
  }
}

enum ImageExport {
  private final class Receipt { var identifier: String? }

  @discardableResult static func save(_ data: Data) async throws -> String? {
    let receipt = Receipt()
    try await PHPhotoLibrary.shared().performChanges {
      let options = PHAssetResourceCreationOptions()
      options.originalFilename = "Shot42.png"
      let create = PHAssetCreationRequest.forAsset()
      create.addResource(with: .photo, data: data, options: options)
      receipt.identifier = create.placeholderForCreatedAsset?.localIdentifier
    }
    return receipt.identifier
  }
}

// A cleanup request can only refer to the inputs of a successful album save.
// Never infer originals from their date, position, or visual similarity.
struct PhotoCleanup {
  let originals: [OriginalPhoto]
  let savedID: String
  var ids: Set<String> { Set(originals.map(\.id)) }

  init?(batch: PhotoBatch, mode: JoinMode, savedID: String?) {
    guard mode == .scroll, let savedID, !savedID.isEmpty, batch.images.count > 1,
      batch.originals.count == batch.images.count
    else { return nil }
    self.originals = batch.originals
    self.savedID = savedID
    guard ids.count == originals.count, !ids.contains(savedID), sources() != nil else { return nil }
  }

  private func sources() -> PHFetchResult<PHAsset>? {
    let access = PHPhotoLibrary.authorizationStatus(for: .readWrite)
    guard access == .authorized || access == .limited,
      PHAsset.fetchAssets(withLocalIdentifiers: [savedID], options: nil).count == 1
    else { return nil }
    let found = PHAsset.fetchAssets(withLocalIdentifiers: Array(ids), options: nil)
    guard found.count == originals.count else { return nil }
    for i in 0..<found.count {
      let asset = found.object(at: i)
      guard asset.mediaType == .image, asset.canPerform(.delete),
        originals.contains(where: {
          $0.id == asset.localIdentifier && $0.modified == asset.modificationDate
        })
      else { return nil }
    }
    return found
  }

  func deleteConfirmed() async throws -> Bool {
    // The library can change while the confirmation is on screen.
    guard let assets = sources() else { return false }
    do {
      try await PHPhotoLibrary.shared().performChanges {
        PHAssetChangeRequest.deleteAssets(assets)
      }
      return true
    } catch let error as NSError
      where error.domain == PHPhotosErrorDomain
      && error.code == PHPhotosError.Code.userCancelled.rawValue
    {
      return false
    }
  }
}

#Preview {
  JoinButtons(count: 3) { _ in }
}
