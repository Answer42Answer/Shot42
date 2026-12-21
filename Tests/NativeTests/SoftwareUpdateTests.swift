import Foundation
import Sparkle
import XCTest

@testable import SafeShot

final class SoftwareUpdateTests: XCTestCase {
  private func wrap(_ error: Error) -> NSError {
    NSError(domain: SUSparkleErrorDomain, code: 2001, userInfo: [NSUnderlyingErrorKey: error])
  }

  func testTransientNetworkFailuresPermitOneAlternate() {
    for (code, kind) in [
      (URLError.Code.timedOut, UpdateCheckFailure.Kind.timeout),
      (.networkConnectionLost, .unreachable), (.cannotConnectToHost, .unreachable),
      (.cannotFindHost, .dns), (.dnsLookupFailed, .dns),
    ] {
      let result = UpdateCheckFailure.classify(wrap(wrap(URLError(code))))
      XCTAssertEqual(result.kind, kind)
      XCTAssertTrue(result.canTryAlternate)
      XCTAssertEqual(result.code, "URL \(code.rawValue)")
    }
    XCTAssertTrue(UpdateCheckFailure.deadline.canTryAlternate)
  }

  func testCancellationOfflineAndTrustFailuresStop() {
    for (code, kind) in [
      (URLError.Code.cancelled, UpdateCheckFailure.Kind.unknown),
      (.notConnectedToInternet, .offline), (.userAuthenticationRequired, .restricted),
      (.secureConnectionFailed, .tls), (.serverCertificateUntrusted, .tls),
      (.clientCertificateRejected, .tls),
    ] {
      let result = UpdateCheckFailure.classify(wrap(URLError(code)))
      XCTAssertEqual(result.kind, kind)
      XCTAssertFalse(result.canTryAlternate)
    }
    for code in [1000, 3001, 3002] {
      let invalid = NSError(domain: SUSparkleErrorDomain, code: code,
        userInfo: [NSUnderlyingErrorKey: URLError(.timedOut)])
      let result = UpdateCheckFailure.classify(invalid)
      XCTAssertEqual(result.kind, .invalidFeed)
      XCTAssertFalse(result.canTryAlternate)
    }
  }

  func testNestedSparkleHTTPFailuresOnlyExposeStatus() {
    for status in [401, 403, 407, 429, 451, 500, 503, 504] {
      // Sparkle's download driver wraps the response twice.
      let detail = "A network error occurred while downloading https://example.org/?private. error (\(status))"
      let error = NSError(domain: SUSparkleErrorDomain, code: 2001,
        userInfo: [NSLocalizedDescriptionKey: detail])
      let result = UpdateCheckFailure.classify(wrap(wrap(error)))
      XCTAssertEqual(result.code, "HTTP \(status)")
      XCTAssertEqual(result.canTryAlternate, status >= 500)
      if [401, 403, 407, 451].contains(status) { XCTAssertEqual(result.kind, .restricted) }
    }
  }

  func testUnknownCauseDoesNotExposeNetworkDetailsOrRetry() {
    let error = NSError(domain: "Other", code: 42,
      userInfo: [NSLocalizedDescriptionKey: "private information (503)"])
    let result = UpdateCheckFailure.classify(wrap(error))
    XCTAssertEqual(result.kind, .unknown)
    XCTAssertFalse(result.canTryAlternate)
    XCTAssertEqual(result.code, "Sparkle 2001")
  }

  func testValidatedBrowserDownloadURLAcceptsOfficialReleaseAndRejectsUntrustedHosts() {
    let valid = URL(
      string:
        "https://github.com/Answer42Answer/homebrew-shot42/releases/download/v0.4.15/Shot42-0.4.15-macOS-arm64.dmg"
    )!
    let validOSS = URL(
      string: "https://answer42.oss-cn-shanghai.aliyuncs.com/shot42/Shot42-0.4.16-macOS-arm64.dmg"
    )!
    XCTAssertEqual(SoftwareUpdates.validatedBrowserDownloadURL(valid), valid)
    XCTAssertEqual(SoftwareUpdates.validatedBrowserDownloadURL(validOSS), validOSS)
    XCTAssertEqual(SoftwareUpdates.validatedBrowserDownloadURL(nil), ShotBrand.releasesURL)
    XCTAssertEqual(
      SoftwareUpdates.validatedBrowserDownloadURL(
        URL(string: "http://github.com/Answer42Answer/homebrew-shot42/releases/download/v0.4.15/a.dmg")),
      ShotBrand.releasesURL)
    XCTAssertEqual(
      SoftwareUpdates.validatedBrowserDownloadURL(
        URL(string: "http://answer42.oss-cn-shanghai.aliyuncs.com/shot42/Shot42-0.4.16-macOS-arm64.dmg")),
      ShotBrand.releasesURL)
    XCTAssertEqual(
      SoftwareUpdates.validatedBrowserDownloadURL(
        URL(string: "https://answer42.oss-cn-shanghai.aliyuncs.com/other/Shot42-0.4.16-macOS-arm64.dmg")),
      ShotBrand.releasesURL)
    XCTAssertEqual(
      SoftwareUpdates.validatedBrowserDownloadURL(
        URL(string: "https://answer42.oss-cn-shanghai.aliyuncs.com/shot42/evil.pkg")),
      ShotBrand.releasesURL)
    XCTAssertEqual(
      SoftwareUpdates.validatedBrowserDownloadURL(
        URL(string: "https://evil.example.com/Answer42Answer/homebrew-shot42/releases/download/v0.4.15/a.dmg")),
      ShotBrand.releasesURL)
    XCTAssertEqual(
      SoftwareUpdates.validatedBrowserDownloadURL(
        URL(string: "https://github.com/other/repo/releases/download/v1.0.0/a.dmg")),
      ShotBrand.releasesURL)
  }

  func testOSSMirrorURLDerivationAndFeedOrdering() {
    let gh = URL(
      string:
        "https://github.com/Answer42Answer/homebrew-shot42/releases/download/v0.4.16/Shot42-0.4.16-macOS-arm64.dmg"
    )!
    XCTAssertEqual(
      SoftwareUpdates.ossMirrorDownloadURL(for: gh),
      URL(string: "https://answer42.oss-cn-shanghai.aliyuncs.com/shot42/Shot42-0.4.16-macOS-arm64.dmg"))
    XCTAssertNil(
      SoftwareUpdates.ossMirrorDownloadURL(
        for: URL(string: "https://github.com/Answer42Answer/homebrew-shot42/releases/latest")))
    XCTAssertNil(
      SoftwareUpdates.ossMirrorDownloadURL(
        for: URL(string: "https://evil.example.com/Shot42-0.4.16-macOS-arm64.dmg")))

    let p = "https://raw.githubusercontent.com/Answer42Answer/homebrew-shot42/main/appcast.xml"
    let a = "https://answer42answer.github.io/homebrew-shot42/appcast.xml"
    let m = "https://answer42.oss-cn-shanghai.aliyuncs.com/shot42/appcast.xml"
    XCTAssertEqual(
      SoftwareUpdates.orderedFeeds(primary: p, alternate: a, mirror: m, preferMirror: false),
      [p, a, m])
    XCTAssertEqual(
      SoftwareUpdates.orderedFeeds(primary: p, alternate: a, mirror: m, preferMirror: true),
      [m, p, a])
    XCTAssertEqual(
      SoftwareUpdates.orderedFeeds(primary: p, alternate: p, mirror: m, preferMirror: false),
      [p, m])
  }

  func testUserCancellationDetection() {
    XCTAssertTrue(SoftwareUpdates.isUserCancelled(CocoaError(.userCancelled)))
    XCTAssertTrue(SoftwareUpdates.isUserCancelled(URLError(.cancelled)))
    XCTAssertTrue(SoftwareUpdates.isUserCancelled(wrap(URLError(.cancelled))))
    XCTAssertFalse(SoftwareUpdates.isUserCancelled(wrap(URLError(.networkConnectionLost))))
    XCTAssertFalse(SoftwareUpdates.isUserCancelled(wrap(URLError(.timedOut))))
  }
}
