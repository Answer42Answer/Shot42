import AppKit
import XCTest

@testable import SafeShot

final class PermissionGuideTests: XCTestCase {
  func testPlacementAnchorsBelowSystemSettingsWhenRoomExists() {
    let visible = CGRect(x: 0, y: 0, width: 1440, height: 900)
    let settings = CGRect(x: 360, y: 260, width: 715, height: 560)
    let frame = PermissionGuidePlacement.panelFrame(visibleFrame: visible, settingsFrame: settings)

    XCTAssertEqual(frame.size, PermissionGuidePlacement.panelSize)
    XCTAssertEqual(frame.maxY, settings.minY - 14)
    XCTAssertEqual(frame.midX, settings.midX, accuracy: 1)
    XCTAssertTrue(visible.contains(frame))
  }

  func testPlacementClampsHorizontallyWithinVisibleFrame() {
    let visible = CGRect(x: 0, y: 0, width: 1440, height: 900)
    let rightEdge = CGRect(x: 1100, y: 280, width: 600, height: 520)
    let rightFrame = PermissionGuidePlacement.panelFrame(
      visibleFrame: visible, settingsFrame: rightEdge)
    XCTAssertLessThanOrEqual(rightFrame.maxX, visible.maxX - 18)

    let leftEdge = CGRect(x: -200, y: 280, width: 500, height: 520)
    let leftFrame = PermissionGuidePlacement.panelFrame(
      visibleFrame: visible, settingsFrame: leftEdge)
    XCTAssertGreaterThanOrEqual(leftFrame.minX, visible.minX + 18)
  }

  func testPlacementPlacesAboveWhenBelowIsBlocked() {
    let visible = CGRect(x: 0, y: 0, width: 1440, height: 900)
    let lowSettings = CGRect(x: 360, y: 40, width: 715, height: 520)
    let frame = PermissionGuidePlacement.panelFrame(
      visibleFrame: visible, settingsFrame: lowSettings)

    XCTAssertEqual(frame.minY, lowSettings.maxY + 14)
    XCTAssertTrue(visible.contains(frame))
  }

  func testPlacementDocksAtBottomCenterWhenNoRoomAboveOrBelow() {
    let visible = CGRect(x: 0, y: 0, width: 1440, height: 900)
    let tallSettings = CGRect(x: 360, y: 40, width: 715, height: 820)
    let frame = PermissionGuidePlacement.panelFrame(
      visibleFrame: visible, settingsFrame: tallSettings)

    XCTAssertEqual(frame.minY, visible.minY + 24)
    XCTAssertEqual(frame.midX, tallSettings.midX, accuracy: 1)
  }

  func testPlacementFallsBackToBottomCenterWithoutSettingsWindow() {
    let visible = CGRect(x: 0, y: 0, width: 1440, height: 900)
    let frame = PermissionGuidePlacement.panelFrame(visibleFrame: visible, settingsFrame: nil)

    XCTAssertEqual(frame.minY, visible.minY + 48)
    XCTAssertEqual(frame.midX, visible.midX, accuracy: 1)
  }

  @MainActor func testModelTransitionsOnRefreshAndTracksExternalDrop() {
    var allowed = false
    var grantedCallbacks = 0
    let model = PermissionGuideModel(
      appURL: URL(fileURLWithPath: "/Applications/Shot42.app"),
      checkAccess: { allowed },
      openSettings: {},
      relaunch: {})
    model.onGranted = { grantedCallbacks += 1 }

    XCTAssertFalse(model.granted)
    XCTAssertFalse(model.didDropExternally)

    model.isDragging = true
    model.handleDragEnded(operation: [])
    XCTAssertFalse(model.isDragging)
    XCTAssertFalse(model.didDropExternally)

    model.isDragging = true
    model.handleDragEnded(operation: .copy)
    XCTAssertFalse(model.isDragging)
    XCTAssertTrue(model.didDropExternally)
    XCTAssertEqual(grantedCallbacks, 0)

    allowed = true
    model.refresh()
    XCTAssertTrue(model.granted)
    XCTAssertEqual(grantedCallbacks, 1)

    model.refresh()
    XCTAssertEqual(grantedCallbacks, 1)
  }

  @MainActor func testDraggableAppViewSupportsFirstMouseCopyDrag() {
    let view = DraggableAppView(appURL: URL(fileURLWithPath: "/Applications/Shot42.app"))
    XCTAssertTrue(view.acceptsFirstMouse(for: nil))
    XCTAssertFalse(view.mouseDownCanMoveWindow)
    XCTAssertEqual(view.sourceOperationMask(for: .outsideApplication), .copy)
  }

  func testPermissionPaneURLs() {
    XCTAssertEqual(
      PermissionPane.screenRecording.settingsURL.absoluteString,
      "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
    XCTAssertEqual(
      PermissionPane.microphone.settingsURL.absoluteString,
      "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")
  }
}
