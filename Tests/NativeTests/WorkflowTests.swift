import AppKit
import XCTest

@testable import SafeShot

final class WorkflowTests: XCTestCase {
  func testNegativeScreenCoordinatesAndDifferentScales() {
    let s = ScreenSpace(
      frame: CGRect(x: -397, y: 1117, width: 2560, height: 1440), primaryHeight: 1117)
    let r = s.local(CGRect(x: -140, y: -1270, width: 600, height: 450))
    XCTAssertEqual(r, CGRect(x: 257, y: 170, width: 600, height: 450))
    XCTAssertEqual(s.global(r), CGRect(x: -140, y: 1937, width: 600, height: 450))
    for scale: CGFloat in [1, 1.25, 1.5, 2] {
      let m = Mask(mode: .pixel, step: 10, pad: 2, light: false, seed: 19)
      let outer = m.bounds(r, scale: scale, crop: CGRect(x: 0, y: 0, width: 5000, height: 5000))
      XCTAssertEqual(outer.minX, floor(255 * scale))
      XCTAssertEqual(outer.maxY, ceil(622 * scale))
    }
  }
  func testArrowTipEndsExactlyAtPointerAndCanBeSelected() throws {
    for weight: CGFloat in [2, 3, 5, 8] {
      for length: CGFloat in [5, 20, 75] {
        let arrow = Mark(
          tool: .arrow,
          points: [CGPoint(x: 12, y: 30), CGPoint(x: 12 + length, y: 30)],
          width: weight, color: .red)
        XCTAssertEqual(arrow.extent.maxX, 12 + length, accuracy: 0.001)
        XCTAssertTrue(arrow.hit(CGPoint(x: 12 + length / 2, y: 30), slop: 0))
        let r = try Raster(120, 60)
        arrow.paint(r.context)
        r.context.flush()
        for x in Int(12 + length)..<120 {
          XCTAssertEqual(r.bytes[(30 * 120 + x) * 4 + 3], 0)
        }
      }
    }
  }

  func testHistoryAndMaskImmutability() throws {
    var edits = EditHistory()
    let box = CGRect(x: 0, y: 0, width: 80, height: 80)
    let mark = Mark(
      tool: .mask, points: [CGPoint(x: 2, y: 5), CGPoint(x: 40, y: 42)], width: 4, color: .black)
    XCTAssertEqual(mark.moved(dx: 10, dy: 9, within: box), mark)
    XCTAssertEqual(mark.adjusted(2, to: .zero), mark)
    XCTAssertFalse(mark.hit(CGPoint(x: 2, y: 5), slop: 10))
    edits.replace([mark])
    var line = mark
    line.tool = .line
    let moved = line.moved(dx: -100, dy: 10, within: box)
    XCTAssertEqual(moved.points[0], CGPoint(x: 0, y: 15))
    edits.replace([mark, line])
    edits.replace([mark, moved])
    edits.travel(redo: false)
    XCTAssertEqual(edits.marks, [mark, line])
    edits.travel(redo: true)
    XCTAssertEqual(edits.marks, [mark, moved])
    edits.travel(redo: false)
    edits.replace([mark])
    XCTAssertFalse(edits.canRedo)
    edits.resetCrop()
    XCTAssertEqual(edits.marks, [mark])
  }
  @MainActor func testPinZoomFollowsPointerOnNegativeDisplay() async {
    let frame = CGRect(x: -700, y: 1400, width: 400, height: 200)
    let zoomed = PinnedImage.zoomFrame(
      frame, size: CGSize(width: 600, height: 300),
      anchor: CGPoint(x: -600, y: 1550))
    XCTAssertEqual(zoomed, CGRect(x: -750, y: 1325, width: 600, height: 300))
    XCTAssertEqual(
      PinnedImage.zoomFrame(
        zoomed, size: frame.size,
        anchor: CGPoint(x: -600, y: 1550)), frame)
  }

  func testReservedCaptureAndEditingShortcuts() {
    for key in ["SD4", "CSD4", "CSD3", "CSD6", "DC", "SDZ"] {
      XCTAssertTrue(BindingKey(value: key).reserved)
    }
    for key in ["CS4", "CS5", "CS6", "CO4", "CO5"] {
      XCTAssertFalse(BindingKey(value: key).reserved)
    }
  }

  func testDefaultShortcutsRollBackEveryPartialRegistration() {
    for conflict in Action.allCases {
      var held = Set<String>()
      let result = HotKeys.reserveDefaults { action, value -> String? in
        if action == conflict { return nil }
        XCTAssertTrue(held.insert(value).inserted)
        return value
      } release: {
        held.remove($0)
      }
      XCTAssertEqual(result.conflict, conflict)
      XCTAssertTrue(result.refs.isEmpty)
      XCTAssertTrue(held.isEmpty)
    }
    let result = HotKeys.reserveDefaults { _, value in
      value
    } release: { _ in
      XCTFail()
    }
    XCTAssertNil(result.conflict)
    for action in Action.allCases { XCTAssertEqual(result.refs[action], action.suggested) }
  }

  func testShortcutKeyMapping() {
    XCTAssertEqual(
      Action.allCases.map { BindingKey(value: $0.suggested).code },
      [21, 23, 20, 22, 26, 28, 25, 35, 15])
    XCTAssertEqual(BindingKey(value: "CS4").name, "⌃⇧4")
    XCTAssertNil(BindingKey(value: "").code)
    let codes = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ").compactMap {
      BindingKey(value: "CS" + String($0)).code
    }
    XCTAssertEqual(Set(codes).count, 36)
  }
  func testPinnedChromeAndRecoveryAfterDroppedFrames() throws {
    let page = try Raster(230, 1200)
    var rng: UInt32 = 1988
    for i in 0..<(page.h * page.w) {
      rng = rng &* 1_664_525 &+ 1_013_904_223
      memset(page.bytes + 4 * i, Int32(rng >> 24), 3)
      page.bytes[4 * i + 3] = 255
    }
    let width = page.w
    let height = 400
    let stride = width * 4
    func frame(_ y: Int, dynamic: Bool = false) throws -> CGImage {
      let r = try Raster(width, height)
      memcpy(r.bytes, page.bytes + y * stride, height * stride)
      for i in 0..<(height * width) where i / width < 76 || i / width >= 335 {
        memset(r.bytes + 4 * i, Int32(i / width < 76 ? 25 : 83), 3)
      }
      if dynamic { memset(r.bytes + 150 * stride, 255, stride * 20) }
      return try r.image()
    }
    let s = try Stitcher(frame(0))
    XCTAssertEqual(try s.add(frame(40)), 40)
    XCTAssertEqual(try s.add(frame(40)), 0)
    XCTAssertEqual(try s.add(frame(400)), -1)
    XCTAssertEqual(try s.add(frame(120, dynamic: true)), -1)
    XCTAssertEqual(s.height, 440)
    for pair in [(120, 80), (240, 120), (370, 130), (381, 11)] {
      XCTAssertEqual(try s.add(frame(pair.0)), pair.1)
    }
    let out = try Raster(s.finish())
    XCTAssertEqual(out.h, 781)
    guard out.h == 781 else { return }
    XCTAssertEqual(
      memcmp(out.bytes + 76 * stride, page.bytes + 76 * stride, (781 - 76 - 65) * stride), 0)
    XCTAssertEqual(out.bytes[0], 25)
    XCTAssertEqual(out.bytes[780 * stride], 83)
    let thumb = try Raster(s.thumbnail())
    XCTAssertTrue(thumb.w <= 120 && thumb.h <= 190)
    for y in 0..<thumb.h {
      XCTAssertEqual(thumb.bytes[y * thumb.w * 4], out.bytes[(y * out.h / thumb.h) * stride])
    }
  }
  func testResourceLimits() throws {
    let base = try Raster(64, 100)
    let s = try Stitcher(base.image())
    XCTAssertThrowsError(try s.add(Raster(63, 100).image()))
    XCTAssertEqual(s.height, 100)
    XCTAssertThrowsError(try Raster(10000, 10000))
  }
}
