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
  private var updater: SPUUpdater?
  private var deadline: Task<Void, Never>?
  private var pendingFailure: UpdateCheckFailure?
  private var firstFailure: UpdateCheckFailure?
  private let primary = Bundle.main.infoDictionary?["SUFeedURL"] as? String
  private let alternate = Bundle.main.infoDictionary?["Shot42AlternateFeedURL"] as? String
  private var hasActiveWork: () -> Bool = { false }

  func start(hasActiveWork: @escaping () -> Bool) {
    guard updater == nil, Bundle.main.bundleIdentifier == "studio.safeshot.mac" else { return }
    self.hasActiveWork = hasActiveWork
    let driver = UpdateUserDriver(hostBundle: .main, delegate: self)
    driver.owner = self
    let updater = SPUUpdater(
      hostBundle: .main, applicationBundle: .main, userDriver: driver, delegate: self)
    do {
      try updater.start()
    } catch {
      NSAlert(error: error).runModal()
      return
    }
    self.updater = updater
    updater.publisher(for: \.canCheckForUpdates).assign(to: &$canCheck)
    updater.publisher(for: \.automaticallyChecksForUpdates).assign(
      to: &$checksAutomatically)
  }

  var title: String {
    if let version = availableVersion {
      return tr("查看更新 \(version)…", "View Update \(version)…")
    }
    return tr("检查更新…", "Check for Updates…")
  }

  func enableAutomaticChecks(_ enabled: Bool) {
    updater?.automaticallyChecksForUpdates = enabled
  }

  func validateMenuItem(_ item: NSMenuItem) -> Bool {
    item.title = title
    return canCheck
  }

  @objc func check() {
    guard canCheck, let updater else { return }
    NSApp.activate(ignoringOtherApps: true)
    updater.checkForUpdates()
  }

  func feedURLString(for updater: SPUUpdater) -> String? {
    firstFailure == nil ? primary : alternate
  }

  // A deadline only applies while Sparkle is fetching a user-requested feed.
  // Scheduled checks, release notes and installation never arm this timer.
  fileprivate func beginCheck(cancel: @escaping () -> Void) {
    deadline?.cancel()
    deadline = Task { @MainActor [weak self] in
      do {
        try await Task.sleep(for: .seconds(UpdateCheckFailure.timeoutSeconds))
      } catch { return }
      guard let self, !Task.isCancelled else { return }
      pendingFailure = .deadline
      cancel()
    }
  }

  fileprivate func endCheck() {
    deadline?.cancel()
    deadline = nil
    pendingFailure = nil
    firstFailure = nil
  }

  func updater(_ updater: SPUUpdater, didFinishLoading appcast: SUAppcast) {
    endCheck()
  }

  fileprivate func handleCheckError(_ error: Error) -> Bool {
    guard deadline != nil else { return false }
    deadline?.cancel()
    pendingFailure = .classify(error)
    return true
  }

  func updater(
    _ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: Error?
  ) {
    let issue = pendingFailure
    let previous = firstFailure
    endCheck()
    guard let issue else { return }

    // Sparkle has dismissed its progress UI and released the previous session.
    // A second attempt still goes through all of Sparkle's signature checks.
    if previous == nil, issue.canTryAlternate, let alternate, alternate != primary {
      firstFailure = issue
      updater.checkForUpdates()
      return
    }

    var details: [String] = []
    func append(_ address: String?, _ failure: UpdateCheckFailure) {
      guard let address, let host = URL(string: address)?.host else { return }
      details.append("\(host)  ·  \(failure.code)")
    }
    if let previous { append(primary, previous) }
    append(previous == nil ? primary : alternate, issue)
    let alert = NSAlert()
    alert.messageText = issue.message
    alert.informativeText = issue.advice + "\n\n" + details.joined(separator: "\n")
    alert.addButton(withTitle: tr("重新检查", "Try Again"))
    alert.addButton(withTitle: tr("取消", "Cancel"))
    if alert.runModal() == .alertFirstButtonReturn { check() }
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

// Keep Sparkle's standard UI and installation lifecycle. Only intercept errors
// from a pending manual feed check, before a signed appcast has been loaded.
private final class UpdateUserDriver: SPUStandardUserDriver {
  weak var owner: SoftwareUpdates?

  override func showUserInitiatedUpdateCheck(cancellation: @escaping () -> Void) {
    owner?.beginCheck(cancel: cancellation)
    super.showUserInitiatedUpdateCheck { [weak self] in
      self?.owner?.endCheck()
      cancellation()
    }
  }

  override func showUpdaterError(_ error: Error, acknowledgement: @escaping () -> Void) {
    if owner?.handleCheckError(error) == true {
      acknowledgement()
    } else {
      super.showUpdaterError(error, acknowledgement: acknowledgement)
    }
  }
}
