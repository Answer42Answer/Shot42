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
  private var feedAttemptIndex = 0
  private var attemptFailures: [(url: String, failure: UpdateCheckFailure)] = []
  private var preferMirrorForNextCheck = false
  private var latestDownloadURL: URL?
  private var pendingDownloadFailure: (failure: UpdateCheckFailure, url: URL, autoMirror: Bool)?
  private let primary = Bundle.main.infoDictionary?["SUFeedURL"] as? String
  private let alternate = Bundle.main.infoDictionary?["Shot42AlternateFeedURL"] as? String
  private let mirror = Bundle.main.infoDictionary?["Shot42MirrorFeedURL"] as? String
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

  nonisolated static func orderedFeeds(
    primary: String?, alternate: String?, mirror: String?, preferMirror: Bool
  ) -> [String] {
    let raw = preferMirror ? [mirror, primary, alternate] : [primary, alternate, mirror]
    var result: [String] = []
    for entry in raw {
      guard let entry, !entry.isEmpty, !result.contains(entry) else { continue }
      result.append(entry)
    }
    return result
  }

  private func currentFeeds() -> [String] {
    Self.orderedFeeds(
      primary: primary, alternate: alternate, mirror: mirror,
      preferMirror: preferMirrorForNextCheck)
  }

  func feedURLString(for updater: SPUUpdater) -> String? {
    let feeds = currentFeeds()
    guard !feeds.isEmpty else { return nil }
    return feeds[min(feedAttemptIndex, feeds.count - 1)]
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

  fileprivate func endCheck(resetMirror: Bool = false) {
    deadline?.cancel()
    deadline = nil
    pendingFailure = nil
    feedAttemptIndex = 0
    attemptFailures.removeAll()
    if resetMirror { preferMirrorForNextCheck = false }
  }

  func updater(_ updater: SPUUpdater, didFinishLoading appcast: SUAppcast) {
    endCheck(resetMirror: false)
  }

  nonisolated static func isOfficialDMGFilename(_ name: String) -> Bool {
    guard name.hasPrefix("Shot42-"), name.hasSuffix("-macOS-arm64.dmg") else { return false }
    let version = name.dropFirst("Shot42-".count).dropLast("-macOS-arm64.dmg".count)
    let parts = version.split(separator: ".", omittingEmptySubsequences: false)
    return parts.count == 3 && parts.allSatisfy { !$0.isEmpty && $0.allSatisfy(\.isNumber) }
  }

  nonisolated static func isOSSMirrorURL(_ url: URL?) -> Bool {
    guard let url,
      url.scheme?.lowercased() == "https",
      url.host?.lowercased() == ShotBrand.ossMirrorBaseURL.host?.lowercased(),
      url.path.hasPrefix("/shot42/")
    else { return false }
    let name = String(url.path.dropFirst("/shot42/".count))
    return !name.contains("/") && isOfficialDMGFilename(name)
  }

  nonisolated static func validatedBrowserDownloadURL(_ candidate: URL?) -> URL {
    guard let candidate, candidate.scheme?.lowercased() == "https" else {
      return ShotBrand.releasesURL
    }
    if candidate.host?.lowercased() == "github.com",
      candidate.path.hasPrefix("/Answer42Answer/homebrew-shot42/releases/")
    {
      return candidate
    }
    if isOSSMirrorURL(candidate) {
      return candidate
    }
    return ShotBrand.releasesURL
  }

  nonisolated static func ossMirrorDownloadURL(for candidate: URL?) -> URL? {
    let validated = validatedBrowserDownloadURL(candidate)
    guard validated != ShotBrand.releasesURL else { return nil }
    let filename = validated.lastPathComponent
    guard isOfficialDMGFilename(filename) else { return nil }
    return ShotBrand.ossMirrorBaseURL.appendingPathComponent(filename)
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
    let url = Self.validatedBrowserDownloadURL(latestDownloadURL)
    let autoMirror =
      classified.canTryAlternate && mirror != nil && !preferMirrorForNextCheck
      && !Self.isOSSMirrorURL(latestDownloadURL)
    pendingDownloadFailure = (classified, url, autoMirror)
    return true
  }

  func updater(
    _ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: Error?
  ) {
    if let dl = pendingDownloadFailure {
      pendingDownloadFailure = nil
      if dl.autoMirror {
        endCheck(resetMirror: false)
        preferMirrorForNextCheck = true
        updater.checkForUpdates()
        return
      }
      let wasMirror = preferMirrorForNextCheck || Self.isOSSMirrorURL(latestDownloadURL)
      endCheck(resetMirror: true)
      let ossURL = Self.ossMirrorDownloadURL(for: latestDownloadURL)
      let alert = NSAlert()
      alert.messageText = tr("下载更新包失败", "Failed to Download Update")
      alert.informativeText =
        tr(
          "连接安装包服务器中断或超时。你可以立即重试，或使用国内镜像 / 浏览器下载最新版 DMG 拖入「应用程序」完成更新。",
          "Connection to the update download server was interrupted or timed out. You can retry now, or download the latest DMG in your browser and drag Shot42 to Applications."
        ) + "\n\n" + dl.failure.code
      alert.addButton(
        withTitle: !wasMirror && mirror != nil
          ? tr("切换国内镜像重试", "Retry via Mirror") : tr("重试", "Retry"))
      if let ossURL {
        alert.addButton(withTitle: tr("国内镜像下载", "Download via Mirror"))
        alert.addButton(withTitle: tr("GitHub 下载", "Download from GitHub"))
        alert.addButton(withTitle: tr("取消", "Cancel"))
        switch alert.runModal() {
        case .alertFirstButtonReturn:
          if mirror != nil { preferMirrorForNextCheck = true }
          check()
        case .alertSecondButtonReturn:
          NSWorkspace.shared.open(ossURL)
        case .alertThirdButtonReturn:
          NSWorkspace.shared.open(
            Self.isOSSMirrorURL(dl.url) ? ShotBrand.releasesURL : dl.url)
        default: break
        }
      } else {
        alert.addButton(withTitle: tr("调用浏览器下载", "Download in Browser"))
        alert.addButton(withTitle: tr("取消", "Cancel"))
        switch alert.runModal() {
        case .alertFirstButtonReturn:
          if mirror != nil { preferMirrorForNextCheck = true }
          check()
        case .alertSecondButtonReturn:
          NSWorkspace.shared.open(dl.url)
        default: break
        }
      }
      return
    }

    guard let issue = pendingFailure else {
      endCheck(resetMirror: true)
      return
    }
    deadline?.cancel()
    deadline = nil
    pendingFailure = nil

    let feeds = currentFeeds()
    if feeds.indices.contains(feedAttemptIndex) {
      attemptFailures.append((feeds[feedAttemptIndex], issue))
    }

    // Sparkle has dismissed its progress UI and released the previous session.
    // Every fallback attempt still goes through Sparkle's Ed25519 signature checks.
    if issue.canTryAlternate, feedAttemptIndex + 1 < feeds.count {
      feedAttemptIndex += 1
      updater.checkForUpdates()
      return
    }

    let details = attemptFailures.compactMap { entry -> String? in
      guard let host = URL(string: entry.url)?.host else { return nil }
      return "\(host)  ·  \(entry.failure.code)"
    }
    endCheck(resetMirror: true)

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
