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
}
