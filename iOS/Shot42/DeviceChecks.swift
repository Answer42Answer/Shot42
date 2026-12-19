#if DEBUG
  import Photos
  import UIKit
  import SwiftUI

  struct CheckScreen: View {
    @State private var batch: PhotoBatch?
    @State private var done = false
    @State private var failure: String?
    #if targetEnvironment(simulator)
      @State private var fixture: CleanupFixture?
    #endif
    var body: some View {
      if done {
        #if targetEnvironment(simulator)
          if let fixture { Text(fixture.result()) } else { Album() }
        #else
          Album()
        #endif
      } else if let batch {
        MobileEditor(batch: batch) { done = true }
      } else if let failure {
        Text(failure)
      } else {
        ProgressView().task {
          do {
            #if targetEnvironment(simulator)
              if CommandLine.arguments.contains("--cleanup-fixture") {
                let test = try await CleanupFixture.make()
                fixture = test
                batch = test.batch
                return
              }
            #endif
            batch = try await Task.detached { try DeviceChecks.run() }.value
          } catch {
            failure = error.localizedDescription
            try? "FAIL".write(to: DeviceChecks.report, atomically: true, encoding: .utf8)
          }
        }
      }
    }
  }

  #if targetEnvironment(simulator)
    /// Only the disposable UI-test simulator may create cleanup fixtures.
    private struct CleanupFixture {
      private enum FixtureError: LocalizedError {
        case requiresDisposableLibrary
        var errorDescription: String? {
          "Cleanup test requires an authorized disposable simulator."
        }
      }
      let batch: PhotoBatch
      let before: Set<String>
      let sentinel: String
      static func ids() -> Set<String> {
        let photos = PHAsset.fetchAssets(with: .image, options: nil)
        return Set((0..<photos.count).map { photos.object(at: $0).localIdentifier })
      }
      @MainActor static func make() async throws -> Self {
        guard
          ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"]?.hasPrefix(
            "Shot42-Cleanup-QA-") == true
        else { throw FixtureError.requiresDisposableLibrary }
        var access = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        if access == .notDetermined {
          access = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        }
        guard access == .authorized else { throw FixtureError.requiresDisposableLibrary }
        let images = try [DeviceChecks.page(0), DeviceChecks.page(276)]
        let before = ids()
        guard
          let sentinel = try await ImageExport.save(Raster.png(DeviceChecks.page(500, salt: 18)))
        else { throw ShotError.render }
        var originals = [OriginalPhoto]()
        for image in images {
          guard let id = try await ImageExport.save(Raster.png(image)),
            let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject
          else { throw ShotError.render }
          originals.append(OriginalPhoto(asset))
        }
        return Self(
          batch: PhotoBatch(images: images, mode: .scroll, originals: originals), before: before,
          sentinel: sentinel)
      }
      func result() -> String {
        let current = Self.ids()
        let revised = current.subtracting(before)
        guard before.isSubset(of: current), revised.contains(sentinel),
          revised.isDisjoint(with: batch.originals.map(\.id))
        else { return "cleanup-fail" }
        let outputs = PHAsset.fetchAssets(
          withLocalIdentifiers: Array(revised.subtracting([sentinel])), options: nil)
        guard outputs.count == 3,
          (0..<outputs.count).allSatisfy({
            let image = outputs.object(at: $0)
            return image.pixelWidth == 420 && image.pixelHeight == 1100
          })
        else { return "cleanup-output-fail" }
        return "cleanup-pass"
      }
    }
  #endif

  /// Explicit launch argument only. Never reads Photos, starts capture, or touches the clipboard.
  enum DeviceChecks {
    static func page(_ offset: Int, salt: Int = 0) throws -> CGImage {
      let width = 420
      let height = 824
      let r = try Raster(width, height)
      for y in 0..<height {
        let row = (y < 92 || y >= 754) ? y : y + offset
        let item = (row - 92) / 92
        for x in 0..<width {
          let p = r.bytes + 4 * (y * width + x)
          let fixed = y < 92 || y >= 754
          let badge = (x - 46) * (x - 46) + (row % 92 - 42) * (row % 92 - 42) < 540
          let text =
            x >= 88 && x < 240 + (item * 31 + salt) % 140 && (24...55).contains(row % 92)
            && row % 18 < 10 && (x + row * 13 + salt * 31) % 19 < 15
          let v: UInt8 = fixed ? 238 : text ? 56 : 255
          p[0] = badge && !fixed ? UInt8((item * 67 + salt) % 210) : v
          p[1] = badge && !fixed ? 118 : v
          p[2] = badge && !fixed ? 208 : v
          p[3] = 255
        }
      }
      return try r.image()
    }

    static func run() throws -> PhotoBatch {
      let a = try page(0)
      let b = try page(276)
      let c = try page(552)
      let scroll = try PhotoJoin([c, a, b], mode: .scroll)
      let out = try scroll.render()
      guard scroll.order == [1, 2, 0], out.height == 1376, scroll.seams.allSatisfy(\.verified)
      else { throw ShotError.render }
      let gap = try PhotoJoin([a, b, page(610, salt: 59)], mode: .scroll)
      guard gap.seams[0].verified, !gap.seams[1].verified,
        try PhotoJoin([a, b], mode: .horizontal).render().width == 840,
        try PhotoJoin([a, b], mode: .vertical).render().height == 1648
      else { throw ShotError.render }
      let box = CGRect(x: 50, y: 170, width: 120, height: 60)
      let changed = try Raster(out)
      try changed.cover(box, Mask(), tones: nil)
      let alternate = try changed.image()
      for mode in Mode.allCases {
        var mask = Mask()
        mask.mode = mode
        mask.seed = 42
        mask.step = 12
        mask.pad = 3
        let m = Mark(
          tool: .mask, points: [box.origin, CGPoint(x: box.maxX, y: box.maxY)], width: 3,
          color: .red, mask: mask)
        func result(_ source: CGImage) throws -> Data {
          let rect = CGRect(x: 0, y: 0, width: source.width, height: source.height)
          return try Raster.png(Raster.render(source, crop: rect, scale: 1, marks: [m]))
        }
        guard try result(out) == result(alternate) else { throw ShotError.render }
      }
      var mark = Watermark()
      mark.enabled = true
      mark.tiled = true
      let original = try Raster.png(out)
      mark.color = 1
      for angle in [0.0, -30, 90] {
        mark.angle = angle
        let png = try Raster.png(mark.apply(out))
        guard png != original else { throw ShotError.render }
        let stamped = try Raster(PhotoDecoder.image(png))
        let plain = try Raster(out)
        var regions = Set<Int>()
        for y in stride(from: 0, to: plain.h, by: 3) {
          for x in stride(from: 0, to: plain.w, by: 3) {
            let index = 4 * (y * plain.w + x)
            if Int(plain.bytes[index]) - Int(stamped.bytes[index]) > 32 {
              regions.insert(y * 3 / plain.h * 3 + x * 3 / plain.w)
            }
          }
        }
        guard regions.count == 9 else { throw ShotError.render }
      }
      let stroke = Mark(
        tool: .mask,
        points: [CGPoint(x: 36, y: 200), CGPoint(x: 200, y: 200), CGPoint(x: 200, y: 375)],
        width: 68, color: .clear, brush: true)
      let rect = CGRect(x: 0, y: 0, width: out.width, height: out.height)
      let covered = try Raster.render(out, crop: rect, scale: 1, marks: [stroke])
      let coveredAlt = try Raster.render(alternate, crop: rect, scale: 1, marks: [stroke])
      guard try Raster.png(covered) == Raster.png(coveredAlt) else { throw ShotError.render }
      var dims = [Int]()
      for mode in [JoinMode.vertical, .horizontal] {
        var p = try PhotoJoin([a, b], mode: mode)
        p.seams[0] = p.pushed(p.seams[0], at: 0, before: true, pixels: 40)
        p.seams[0] = p.pushed(p.seams[0], at: 0, before: false, pixels: -30)
        let final = try p.render()
        dims.append(mode == .horizontal ? final.width : final.height)
      }
      guard dims == [1578, 770] else { throw ShotError.render }
      let msg =
        "PASS order=2,3,1 auto=420x1376 fixed-bars=ok gap=preserved manual-x=770 manual-y=1578 masks=5 stroke=ok watermarks=3x9"
      print("SHOT42_QA \(msg)")
      try msg.write(to: report, atomically: true, encoding: .utf8)
      let args = CommandLine.arguments
      if args.contains("--gap") { return PhotoBatch(images: gap.input, mode: .scroll) }
      if args.contains("--horizontal") { return PhotoBatch(images: [a, b, c], mode: .horizontal) }
      if args.contains("--vertical") { return PhotoBatch(images: [a, b, c], mode: .vertical) }
      return PhotoBatch(images: [c, a, b], mode: .scroll)
    }
    static var report: URL {
      FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Shot42QA.txt")
    }
  }
#endif
