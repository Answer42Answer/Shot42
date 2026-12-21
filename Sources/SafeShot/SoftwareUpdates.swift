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
  private var latestDownloadURL: URL?
  private var pendingDownloadFailure: (failure: UpdateCheckFailure, url: URL)?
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

  nonisolated static func validatedBrowserDownloadURL(_ candidate: URL?) -> URL {
    guard let candidate,
      candidate.scheme?.lowercased() == "https",
      candidate.host?.lowercased() == "github.com",
      candidate.path.hasPrefix("/Answer42Answer/homebrew-shot42/releases/")
    else {
      return ShotBrand.releasesURL
    }
    return candidate
  }

  nonisolated static func isUserCancelled(_ error: Error) -> Bool {
    var cause: NSError? = error as NSError
    for _ in 0..<8 {
      guard let current = cause else { break }
      if current.domain == NSCocoaErrorDomain && current.code == NSUserCancelledError {
        return true
      }
      if current.domain == NSURLErrorDomain && current.code == URLError.cancelled.rawValue {
        return true
      }
      if current.domain == SUSparkleErrorDomain,
        current.code == Int(SUError.installationCanceledError.rawValue)
      {
        return true
      }
      cause = current.userInfo[NSUnderlyingErrorKey] as? NSError
    }
    return false
  }

  fileprivate func handleUpdaterError(_ error: Error) -> Bool {
    if deadline != nil {
      deadline?.cancel()
      deadline = nil
      pendingFailure = .classify(error)
      return true
    }
    if Self.isUserCancelled(error) { return false }
    let classified = UpdateCheckFailure.classify(error)
    guard classified.kind != .invalidFeed else { return false }
    pendingDownloadFailure = (classified, Self.validatedBrowserDownloadURL(latestDownloadURL))
    return true
  }

  func updater(
    _ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: Error?
  ) {
    if let dl = pendingDownloadFailure {
      pendingDownloadFailure = nil
      endCheck()
      let alert = NSAlert()
      alert.messageText = tr("下载更新包失败", "Failed to Download Update")
      alert.informativeText =
        tr(
          "连接安装包服务器（release-assets.githubusercontent.com）中断或超时。你可以立即重试，或直接调用浏览器下载最新版 DMG 拖入「应用程序」完成更新。",
          "Connection to the release asset server was interrupted or timed out. You can retry now, or download the latest DMG in your browser and drag Shot42 to Applications."
        ) + "\n\n" + dl.failure.code
      alert.addButton(withTitle: tr("重试", "Retry"))
      alert.addButton(withTitle: tr("调用浏览器下载", "Download in Browser"))
      alert.addButton(withTitle: tr("取消", "Cancel"))
      switch alert.runModal() {
      case .alertFirstButtonReturn: check()
      case .alertSecondButtonReturn: NSWorkspace.shared.open(dl.url)
      default: break
      }
      return
    }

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
    if issue.kind != .invalidFeed {
      alert.addButton(withTitle: tr("调用浏览器下载", "Download in Browser"))
      alert.addButton(withTitle: tr("取消", "Cancel"))
      switch alert.runModal() {
      case .alertFirstButtonReturn: check()
      case .alertSecondButtonReturn: NSWorkspace.shared.open(ShotBrand.releasesURL)
      default: break
      }
    } else {
      alert.addButton(withTitle: tr("取消", "Cancel"))
      if alert.runModal() == .alertFirstButtonReturn { check() }
    }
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
    latestDownloadURL = update.fileURL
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
    if owner?.handleUpdaterError(error) == true {
      acknowledgement()
    } else {
      super.showUpdaterError(error, acknowledgement: acknowledgement)
    }
  }
}
