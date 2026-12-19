import PhotosUI
import SwiftUI

// Reuse visible cells for the selection strip. Keep only a bounded set of
// in-memory previews, scoped to the current album.
final class AlbumThumbnails: NSCache<NSString, UIImage> {
  override init() {
    super.init()
    countLimit = 48
    totalCostLimit = 24 * 1024 * 1024
  }
}

// The system picker keeps working without library access. PhotoKit is used
// only for the swipe grid and only for assets the user has authorized.
enum AlbumItem: Hashable {
  case system(PhotosPickerItem)
  case asset(PHAsset)

  func thumbnail(_ cache: AlbumThumbnails) async -> UIImage? {
    switch self {
    case .system:
      guard let data = try? await data(), !Task.isCancelled else { return nil }
      return await Task.detached {
        (try? PhotoDecoder.image(data, maxSide: 180)).map { UIImage(cgImage: $0) }
      }.value
    case .asset(let asset):
      if let image = cache.object(forKey: asset.localIdentifier as NSString) { return image }
      return await withCheckedContinuation { continuation in
        let options = PHImageRequestOptions()
        options.isNetworkAccessAllowed = true
        options.deliveryMode = .highQualityFormat
        PHImageManager.default().requestImage(
          for: asset, targetSize: CGSize(width: 180, height: 180),
          contentMode: .aspectFill, options: options
        ) { image, _ in
          continuation.resume(returning: image)
        }
      }
    }
  }

  func data() async throws -> Data {
    switch self {
    case .system(let item):
      guard let data = try await item.loadTransferable(type: Data.self) else {
        throw ShotError.render
      }
      return data
    case .asset(let asset):
      return try await withCheckedThrowingContinuation { continuation in
        let options = PHImageRequestOptions()
        options.isNetworkAccessAllowed = true
        options.deliveryMode = .highQualityFormat
        PHImageManager.default().requestImageDataAndOrientation(for: asset, options: options) {
          data, _, _, info in
          if let data {
            continuation.resume(returning: data)
          } else {
            continuation.resume(throwing: info?[PHImageErrorKey] as? Error ?? ShotError.render)
          }
        }
      }
    }
  }
}

struct SwipeAlbum: UIViewControllerRepresentable {
  @Binding var items: [AlbumItem]
  let shots: Bool
  let limit: Int
  let thumbnails: AlbumThumbnails

  func makeUIViewController(context: Context) -> SwipeGrid {
    SwipeGrid(selection: $items, shots: shots, limit: limit, thumbnails: thumbnails)
  }
  func updateUIViewController(_ view: SwipeGrid, context: Context) {
    view.update(selection: $items, shots: shots)
  }
}

private final class Tile: UICollectionViewCell {
  let preview = UIImageView()
  let number = UILabel()
  var request: PHImageRequestID = PHInvalidImageRequestID
  var identifier: String?

  override init(frame: CGRect) {
    super.init(frame: frame)
    preview.contentMode = .scaleAspectFill
    preview.clipsToBounds = true
    preview.backgroundColor = .secondarySystemBackground
    contentView.addSubview(preview)
    number.font = .monospacedDigitSystemFont(ofSize: 14, weight: .bold)
    number.textAlignment = .center
    number.textColor = .white
    number.layer.borderWidth = 1.5
    number.layer.borderColor = UIColor.white.cgColor
    number.layer.cornerRadius = 13
    number.clipsToBounds = true
    contentView.addSubview(number)
    isAccessibilityElement = true
  }
  required init?(coder: NSCoder) { fatalError() }
  override func layoutSubviews() {
    super.layoutSubviews()
    preview.frame = contentView.bounds
    number.frame = CGRect(x: bounds.width - 32, y: bounds.height - 32, width: 26, height: 26)
  }
  override func prepareForReuse() {
    super.prepareForReuse()
    if request != PHInvalidImageRequestID { PHImageManager.default().cancelImageRequest(request) }
    identifier = nil
    preview.image = nil
  }
  func show(order: Int?) {
    number.text = order.map { String($0 + 1) }
    number.backgroundColor = order == nil ? .black.withAlphaComponent(0.18) : UIColor(iris)
    preview.alpha = order == nil ? 1 : 0.65
    accessibilityTraits = order == nil ? [.button] : [.button, .selected]
    accessibilityValue = number.text
  }
}

final class SwipeGrid: UICollectionViewController, UIGestureRecognizerDelegate,
  PHPhotoLibraryChangeObserver
{
  private var selection: Binding<[AlbumItem]>
  private var shots: Bool
  private let limit: Int
  private let thumbnails: AlbumThumbnails
  private var assets: PHFetchResult<PHAsset>?
  private let flow = UICollectionViewFlowLayout()
  private lazy var swipe = UIPanGestureRecognizer(target: self, action: #selector(handleSwipe))
  private var initial = [AlbumItem]()
  private var anchor: Int?
  private var last: Int?
  private var timer: CADisplayLink?
  private var cellSide: CGFloat = 0
  private var columns = 3
  private var order: [String: Int] = [:]

  init(selection: Binding<[AlbumItem]>, shots: Bool, limit: Int, thumbnails: AlbumThumbnails) {
    self.thumbnails = thumbnails
    self.selection = selection
    self.limit = limit
    self.shots = shots
    super.init(collectionViewLayout: flow)
  }
  required init?(coder: NSCoder) { fatalError() }
  override func viewDidLoad() {
    super.viewDidLoad()
    collectionView.backgroundColor = .systemBackground
    collectionView.contentInsetAdjustmentBehavior = .never
    collectionView.alwaysBounceVertical = true
    collectionView.register(Tile.self, forCellWithReuseIdentifier: "photo")
    flow.minimumLineSpacing = 2
    flow.minimumInteritemSpacing = 2
    swipe.delegate = self
    swipe.maximumNumberOfTouches = 1
    collectionView.addGestureRecognizer(swipe)
    collectionView.panGestureRecognizer.require(toFail: swipe)
    PHPhotoLibrary.shared().register(self)
    reload()
  }
  deinit { PHPhotoLibrary.shared().unregisterChangeObserver(self) }
  override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    stop()
  }
  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    let width = collectionView.bounds.width
    columns = max(3, Int(width / 125))
    let side = floor((width - CGFloat(columns - 1) * 2) / CGFloat(columns))
    if side > 0 && side != cellSide {
      cellSide = side
      flow.itemSize = CGSize(width: side, height: side)
    }
  }
  nonisolated func photoLibraryDidChange(_ changeInstance: PHChange) {
    Task { @MainActor [weak self] in self?.reload() }
  }
  private func reload() {
    stop()
    thumbnails.removeAllObjects()
    let options = PHFetchOptions()
    options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
    if shots {
      options.predicate = NSPredicate(
        format: "(mediaSubtypes & %d) != 0", PHAssetMediaSubtype.photoScreenshot.rawValue)
    }
    assets = PHAsset.fetchAssets(with: .image, options: options)
    let empty = UILabel()
    empty.textAlignment = .center
    empty.textColor = .secondaryLabel
    empty.text =
      shots ? tr("暂无可用的屏幕快照", "No screenshots available") : tr("暂无可用的照片", "No photos available")
    collectionView.backgroundView = assets?.count == 0 ? empty : nil
    collectionView.reloadData()
  }
  func update(selection: Binding<[AlbumItem]>, shots: Bool) {
    self.selection = selection
    order = [:]
    for (i, item) in selection.wrappedValue.enumerated() {
      if case .asset(let asset) = item { order[asset.localIdentifier] = i }
    }
    if self.shots != shots {
      self.shots = shots
      if isViewLoaded {
        reload()
        collectionView.setContentOffset(.zero, animated: false)
      }
    }
    guard isViewLoaded else { return }
    for case let cell as Tile in collectionView.visibleCells {
      cell.show(order: cell.identifier.flatMap { order[$0] })
    }
  }
  override func collectionView(_ view: UICollectionView, numberOfItemsInSection section: Int) -> Int
  {
    assets?.count ?? 0
  }
  override func collectionView(_ view: UICollectionView, cellForItemAt index: IndexPath)
    -> UICollectionViewCell
  {
    let cell = view.dequeueReusableCell(withReuseIdentifier: "photo", for: index) as! Tile
    guard let asset = assets?.object(at: index.item) else { return cell }
    let key = asset.localIdentifier
    cell.identifier = key
    cell.accessibilityIdentifier = "photo-\(index.item)"
    cell.accessibilityLabel = tr("照片 \(index.item+1)", "Photo \(index.item+1)")
    cell.show(order: order[key])
    let length = max(120, flow.itemSize.width) * traitCollection.displayScale
    cell.request = PHImageManager.default().requestImage(
      for: asset,
      targetSize: CGSize(width: length, height: length), contentMode: .aspectFill, options: nil
    ) { [weak cell, thumbnails] image, _ in
      if cell?.identifier == key, let image {
        cell?.preview.image = image
        if let cg = image.cgImage {
          thumbnails.setObject(image, forKey: key as NSString, cost: cg.bytesPerRow * cg.height)
        }
      }
    }
    return cell
  }
  override func collectionView(_ view: UICollectionView, didSelectItemAt index: IndexPath) {
    view.deselectItem(at: index, animated: false)
    guard let asset = assets?.object(at: index.item) else { return }
    let item = AlbumItem.asset(asset)
    var list = selection.wrappedValue
    if let i = list.firstIndex(of: item) {
      list.remove(at: i)
    } else if list.count < limit {
      list.append(item)
    }
    selection.wrappedValue = list
  }

  func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
    guard gestureRecognizer === swipe else { return true }
    let v = swipe.velocity(in: collectionView)
    return abs(v.x) > abs(v.y)
  }
  private func index(at point: CGPoint) -> Int? {
    guard let assets, assets.count > 0, cellSide > 0, collectionView.bounds.width > 0 else {
      return nil
    }
    let col = min(
      columns - 1, max(0, Int(point.x / (collectionView.bounds.width / CGFloat(columns)))))
    let row = max(0, Int((point.y + 1) / (cellSide + 2)))
    return min(assets.count - 1, row * columns + col)
  }
  @objc private func handleSwipe() {
    switch swipe.state {
    case .began:
      let p = swipe.location(in: collectionView)
      let d = swipe.translation(in: collectionView)
      let start = CGPoint(x: p.x - d.x, y: p.y - d.y)
      guard start.y >= 0, start.y < collectionView.contentSize.height, let i = index(at: start)
      else { return }
      anchor = i
      initial = selection.wrappedValue
      let display = CADisplayLink(target: self, selector: #selector(scrollEdge))
      display.add(to: .main, forMode: .common)
      timer = display
      selectRange()
    case .changed: selectRange()
    case .ended:
      selectRange()
      stop()
    default:
      if anchor != nil { selection.wrappedValue = initial }
      stop()
    }
  }
  private func stop() {
    timer?.invalidate()
    timer = nil
    anchor = nil
    last = nil
    initial = []
  }
  @objc private func scrollEdge() {
    let view = collectionView!
    let y = swipe.location(in: view).y - view.bounds.minY
    let delta = min(0, max(-1, (y - 46) / 46)) + max(0, min(1, (y - view.bounds.height + 46) / 46))
    guard delta != 0 else { return }
    let maxY = max(0, view.contentSize.height - view.bounds.height)
    view.contentOffset.y = min(
      maxY, max(0, view.contentOffset.y + delta * 450 * (timer?.duration ?? 0)))
    selectRange()
  }
  private func selectRange() {
    guard let start = anchor, let assets, let end = index(at: swipe.location(in: collectionView)),
      end != last
    else { return }
    last = end
    let interval = min(start, end)...max(start, end)
    var list = initial
    if initial.contains(.asset(assets.object(at: start))) {
      // Only scan the selected assets, even when dragging across a huge library.
      list.removeAll { item in
        guard case .asset(let asset) = item else { return false }
        return interval.contains(assets.index(of: asset))
      }
    } else {
      for i in stride(from: start, through: end, by: end >= start ? 1 : -1) {
        if list.count >= limit { break }
        let item = AlbumItem.asset(assets.object(at: i))
        if !list.contains(item) { list.append(item) }
      }
    }
    if selection.wrappedValue != list { selection.wrappedValue = list }
  }
}
