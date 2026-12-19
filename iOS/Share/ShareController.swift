import SwiftUI
import UniformTypeIdentifiers

final class ShareController: UIViewController {
  override func viewDidLoad() {
    super.viewDidLoad()
    let providers = (extensionContext?.inputItems as? [NSExtensionItem] ?? []).flatMap {
      $0.attachments ?? []
    }
    .filter { $0.hasItemConformingToTypeIdentifier(UTType.image.identifier) }
    let host = UIHostingController(
      rootView: ShareImport(providers: providers) { [weak self] in
        self?.extensionContext?.completeRequest(returningItems: nil)
      })
    addChild(host)
    host.view.frame = view.bounds
    host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    view.addSubview(host.view)
    host.didMove(toParent: self)
  }
}
private struct ShareImport: View {
  let providers: [NSItemProvider]
  let finish: () -> Void
  @State private var images = [CGImage]()
  @State private var batch: PhotoBatch?
  @State private var error: String?
  @AppStorage(Language.key) private var language = "zh-Hans"
  var body: some View {
    Group {
      if let batch {
        MobileEditor(batch: batch, close: finish)
      } else {
        NavigationStack {
          VStack {
            if let error {
              Text(error).padding()
            } else if images.count != providers.count || images.isEmpty {
              ProgressView()
            } else {
              ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 100))], spacing: 8) {
                  ForEach(images.indices, id: \.self) { i in
                    Image(decorative: images[i], scale: 1).resizable().scaledToFit()
                      .overlay(alignment: .topLeading) {
                        Text("\(i+1)").padding(6).background(.regularMaterial, in: Circle())
                      }
                  }
                }
              }.padding()
              JoinButtons(count: images.count) { batch = PhotoBatch(images: images, mode: $0) }
            }
          }.navigationTitle("Shot42").navigationBarTitleDisplayMode(.inline)
            .toolbar {
              ToolbarItem(placement: .cancellationAction) {
                Button(tr("关闭", "Close"), action: finish)
              }
              ToolbarItem(placement: .primaryAction) { LanguagePicker().labelsHidden() }
            }
        }
      }
    }.tint(iris)
      .task {
        guard images.isEmpty else { return }
        do {
          guard !providers.isEmpty else { throw ShotError.render }
          for provider in providers {
            let data: Data = try await withCheckedThrowingContinuation { cont in
              provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) {
                data, err in
                if let data {
                  cont.resume(returning: data)
                } else {
                  cont.resume(throwing: err ?? ShotError.render)
                }
              }
            }
            let budget = 9_000_000 / providers.count
            let result = try await Task.detached { try PhotoDecoder.image(data, maxPixels: budget) }
              .value
            images.append(result)
          }
          if images.count == 1 { batch = PhotoBatch(images: images, mode: .vertical) }
        } catch { self.error = error.localizedDescription }
      }
  }
}
