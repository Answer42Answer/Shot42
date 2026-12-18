import AppKit
import XCTest

@testable import SafeShot

final class AppearanceTests: XCTestCase {
  func testShot42BrandRetainsBundleIdentityAndCustomExportPrefix() throws {
    let resources = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("Resources", isDirectory: true)
    let info =
      try PropertyListSerialization.propertyList(
        from: Data(contentsOf: resources.appendingPathComponent("Info.plist")), format: nil)
      as? [String: Any]
    XCTAssertEqual(info?["CFBundleIdentifier"] as? String, "studio.safeshot.mac")
    for key in ["CFBundleName", "CFBundleDisplayName", "CFBundleExecutable", "CFBundleIconFile"] {
      XCTAssertEqual(info?[key] as? String, ShotBrand.name)
    }
    let suite = "studio.safeshot.test." + UUID().uuidString
    let prefs = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { prefs.removePersistentDomain(forName: suite) }
    XCTAssertTrue(ExportSettings.filename(defaults: prefs).hasPrefix("Shot42 "))
    prefs.set("调研截图", forKey: "prefix")
    XCTAssertTrue(ExportSettings.filename(defaults: prefs).hasPrefix("调研截图 "))
  }

  func testAppThemeIsIndependentOfRedactionTexture() throws {
    let suite = "studio.safeshot.test." + UUID().uuidString
    let prefs = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { prefs.removePersistentDomain(forName: suite) }
    prefs.set(true, forKey: "light")
    XCTAssertEqual(ShotTheme.current(in: prefs), .system)
    for choice in ShotTheme.allCases {
      prefs.set(choice.rawValue, forKey: ShotTheme.key)
      XCTAssertEqual(ShotTheme.current(in: prefs), choice)
      XCTAssertTrue(prefs.bool(forKey: "light"))
    }
    prefs.set("unknown", forKey: ShotTheme.key)
    XCTAssertEqual(ShotTheme.current(in: prefs), .system)
  }

  func testDockIsVisibleUntilExplicitlyDisabled() throws {
    let suite = "studio.safeshot.test." + UUID().uuidString
    let prefs = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { prefs.removePersistentDomain(forName: suite) }
    XCTAssertEqual(DockIcon.policy(in: prefs), .regular)
    prefs.set(false, forKey: DockIcon.key)
    XCTAssertEqual(DockIcon.policy(in: prefs), .accessory)
    prefs.set(true, forKey: DockIcon.key)
    XCTAssertEqual(DockIcon.policy(in: prefs), .regular)
  }

  func testMaterialResolution() {
    XCTAssertEqual(ShotMaterial.resolve(reduce: true), .solid)
    if #available(macOS 26, *) {
      XCTAssertEqual(ShotMaterial.resolve(reduce: false), .glass)
    } else {
      XCTAssertEqual(ShotMaterial.resolve(reduce: false), .frost)
    }
  }

  @MainActor func testAnnotationPaletteSurvivesThemeChange() async throws {
    let controls = Controls()
    let sample = try Raster(120, 40)
    let image = try sample.image()
    let marks = controls.inks.enumerated().map { index, ink in
      let x = CGFloat(index) * 16 + 7
      return Mark(
        tool: .line, points: [CGPoint(x: x, y: 2), CGPoint(x: x, y: 32)], width: 6, color: ink)
    }
    var results = [Data]()
    for name in [NSAppearance.Name.aqua, .darkAqua] {
      let appearance = try XCTUnwrap(NSAppearance(named: name))
      appearance.performAsCurrentDrawingAppearance {
        if let export = try? SafeImage(
          source: image, crop: CGRect(x: 0, y: 0, width: 120, height: 40), scale: 1, marks: marks)
        {
          results.append(export.png)
        }
      }
    }
    XCTAssertEqual(results.count, 2)
    XCTAssertEqual(results.first, results.last)
  }
}
