import AppKit
import SwiftUI
import XCTest

@testable import SafeShot

@MainActor final class PinEditingTests: XCTestCase {
  private let points = [CGPoint(x: 10, y: 16), CGPoint(x: 120, y: 84)]

  private func canvas(_ app: SafeShotApp) throws -> CanvasView {
    let content = try XCTUnwrap(app.editor?.contentView)
    let scroll = try XCTUnwrap(content.subviews.compactMap { $0 as? NSScrollView }.first)
    return try XCTUnwrap(scroll.documentView as? CanvasView)
  }

  func testRepeatedPinEditsKeepOneWindowAndRestoreOnCancel() async throws {
    _ = NSApplication.shared
    let app = SafeShotApp()
    var restored = [ObjectIdentifier]()
    app.presentShot = { panel, mode in
      XCTAssertFalse(panel.isVisible)
      if mode == .restorePin { restored.append(ObjectIdentifier(panel)) }
    }
    let initial = try CanvasView(Raster(680, 370).image(), scale: 2, fixed: true)
    initial.commit(Mark(tool: .rect, points: points, width: 3, color: .red))
    app.preview(try initial.result(), "已复制", layers: initial.previewLayers)
    let card = try XCTUnwrap(app.quick?.contentView as? NSHostingView<QuickView>)
    card.rootView.perform("pin")
    let panel = try XCTUnwrap(app.pins.values.first)
    let pin = try XCTUnwrap(panel.contentView as? PinnedImage)
    let base = pin.image?.size
    panel.setFrame(CGRect(x: 44, y: 98, width: 225, height: 164), display: false)
    panel.alphaValue = 0.58
    let frame = panel.frame

    app.busy = true
    pin.edit?()
    XCTAssertNil(app.editor)
    app.busy = false
    for i in 1...3 {
      pin.edit?()
      let c = try canvas(app)
      XCTAssertTrue(c.controls.editingPin)
      XCTAssertEqual(c.marks.count, i)
      XCTAssertEqual(c.marks.first, initial.marks.first)
      c.commit(Mark(tool: .arrow, points: points, width: CGFloat(i), color: .green))
      c.controls.action?(.pin)
      XCTAssertNil(app.editor)
      XCTAssertEqual(app.pins.count, 1)
      XCTAssertTrue(app.pins.values.first === panel)
      XCTAssertEqual(pin.layers?.marks, c.marks)
      XCTAssertEqual(panel.frame, frame)
      XCTAssertEqual(panel.alphaValue, 0.58, accuracy: 0.01)
      XCTAssertEqual(pin.image?.size, base)
    }
    let previous = pin.pixels
    pin.edit?()
    let c = try canvas(app)
    c.commit(Mark(tool: .oval, points: points, width: 6, color: .blue))
    c.controls.action?(.cancel)
    XCTAssertTrue(pin.pixels === previous)
    XCTAssertEqual(pin.layers?.marks.count, 4)
    XCTAssertEqual(restored, Array(repeating: ObjectIdentifier(panel), count: 4))
    pin.close?()
    XCTAssertTrue(app.pins.isEmpty)
    XCTAssertNil(app.editor)
  }

  #if DEBUG
    func testOtherPinIsUntouchedAndCommittedMaskCannotBeReopened() async throws {
      _ = NSApplication.shared
      let app = SafeShotApp()
      app.presentShot = { panel, _ in XCTAssertFalse(panel.isVisible) }
      let board = NSPasteboard.withUniqueName()
      defer { board.releaseGlobally() }
      app.reviewClipboard = board
      app.edit(try Raster(700, 400).image())
      let initial = try canvas(app)
      XCTAssertFalse(initial.controls.editingPin)
      initial.commit(Mark(tool: .line, points: points, width: 3, color: .blue))
      initial.controls.action?(.pin)
      let panel = try XCTUnwrap(app.pins.values.first)
      let first = try XCTUnwrap(panel.contentView as? PinnedImage)
      let original = first.pixels
      app.pin(try initial.result())
      let second = try XCTUnwrap(
        app.pins.values.first { $0 !== panel }?.contentView as? PinnedImage)
      let other = second.pixels
      first.edit?()
      let c = try canvas(app)
      initial.controls.action?(.cancel)
      XCTAssertTrue(try canvas(app) === c)
      second.edit?()
      XCTAssertTrue(try canvas(app) === c)
      XCTAssertEqual(c.marks.count, 1)
      c.commit(Mark(tool: .mask, points: points, width: 3, color: .red))
      let masked = try c.result()
      let before = board.changeCount
      c.controls.action?(.pin)
      XCTAssertEqual(board.changeCount, before)
      XCTAssertNil(first.layers)
      XCTAssertFalse(first.pixels === original)
      first.edit?()
      let reopened = try canvas(app)
      XCTAssertTrue(reopened.marks.isEmpty)
      XCTAssertFalse(reopened.controls.undo)
      reopened.history(false)
      XCTAssertEqual(try reopened.result().png, masked.png)
      reopened.commit(Mark(tool: .arrow, points: points, width: 3, color: .yellow))
      let output = try reopened.result()
      reopened.controls.action?(.copy)
      XCTAssertNil(app.editor)
      XCTAssertEqual(board.data(forType: .png), output.png)
      XCTAssertEqual(first.layers?.image, reopened.source)
      XCTAssertTrue(second.pixels === other)
      XCTAssertEqual(app.pins.count, 2)
      first.edit?()
      let last = try canvas(app)
      XCTAssertEqual(last.marks, reopened.marks)
      XCTAssertEqual(try last.result().png, output.png)
      app.editor?.escape?()
      XCTAssertNil(app.editor)
      XCTAssertEqual(app.pins.count, 2)
    }
  #endif
}
