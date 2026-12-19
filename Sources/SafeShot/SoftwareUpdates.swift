import Sparkle
import SwiftUI

/// Sparkle owns the download, signature checks, replacement and relaunch.
/// Only the packaged Mac app starts it, never previews or the test runner.
@MainActor
final class SoftwareUpdates: NSObject, ObservableObject, SPUUpdaterDelegate,
  @preconcurrency SPUStandardUserDriverDelegate, NSMenuItemValidation
{
  @Published private(set) var canCheck = false
  @Published private(set) var checksAutomatically = false
  @Published private(set) var availableVersion: String?
  private var controller: SPUStandardUpdaterController?
  private var hasActiveWork: () -> Bool = { false }

  func start(hasActiveWork: @escaping () -> Bool) {
    guard controller == nil, Bundle.main.bundleIdentifier == "studio.safeshot.mac" else { return }
    self.hasActiveWork = hasActiveWork
    let controller = SPUStandardUpdaterController(
      startingUpdater: false, updaterDelegate: self, userDriverDelegate: self)
    self.controller = controller
    controller.startUpdater()
    controller.updater.publisher(for: \.canCheckForUpdates).assign(to: &$canCheck)
    controller.updater.publisher(for: \.automaticallyChecksForUpdates).assign(
      to: &$checksAutomatically)
  }

  var title: String {
    if let version = availableVersion {
      return tr("查看更新 \(version)…", "View Update \(version)…")
    }
    return tr("检查更新…", "Check for Updates…")
  }

  func enableAutomaticChecks(_ enabled: Bool) {
    controller?.updater.automaticallyChecksForUpdates = enabled
  }

  func validateMenuItem(_ item: NSMenuItem) -> Bool {
    item.title = title
    return canCheck
  }

  @objc func check() {
    guard canCheck, let controller else { return }
    NSApp.activate(ignoringOtherApps: true)
    controller.checkForUpdates(nil)
  }

  // Don't present a scheduled update over a capture or a recording. A manual
  // request can bring an existing update back to the foreground.
  func updater(_ updater: SPUUpdater, mayPerform updateCheck: SPUUpdateCheck) throws {
    if updateCheck != .updates && hasActiveWork() {
      throw CocoaError(.userCancelled)
    }
  }

  var supportsGentleScheduledUpdateReminders: Bool { true }

  func standardUserDriverWillHandleShowingUpdate(
    _ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem, state: SPUUserUpdateState
  ) {
    availableVersion = update.displayVersionString
  }

  func standardUserDriverWillFinishUpdateSession() {
    availableVersion = nil
  }
}
