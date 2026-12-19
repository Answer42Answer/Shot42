import Foundation
import Sparkle

/// Keep the diagnostic suitable for sharing with IT. Never include response bodies,
/// proxy details, query strings or arbitrary error descriptions.
struct UpdateCheckFailure: Equatable {
  enum Kind: Equatable {
    case timeout, offline, dns, unreachable, restricted, tls, invalidFeed, server, unknown
  }

  let kind: Kind
  let code: String

  static let timeoutSeconds = 5
  static let deadline = Self(kind: .timeout, code: "\(timeoutSeconds) s")

  var canTryAlternate: Bool {
    switch kind {
    case .timeout, .dns, .unreachable, .server: return true
    default: return false
    }
  }

  static func classify(_ error: Error) -> Self {
    var cause: NSError? = error as NSError
    var result = Self(kind: .unknown, code: "Error \((error as NSError).code)")
    for _ in 0..<8 {
      guard let current = cause else { break }
      if current.domain == SUSparkleErrorDomain {
        result = Self(kind: .unknown, code: "Sparkle \(current.code)")
        switch SUError(rawValue: Int32(clamping: current.code)) {
        case .appcastParseError, .signatureError, .validationError:
          return Self(kind: .invalidFeed, code: result.code)
        case .downloadError:
          // Sparkle 2.11 wraps HTTP failures without an HTTPURLResponse.
          // Read only the trailing three-digit status, never display the URL.
          if let description = current.userInfo[NSLocalizedDescriptionKey] as? String,
            description.hasSuffix(")"), description.dropLast(4).last == "(",
            let status = Int(description.dropLast().suffix(3)), (400...599).contains(status)
          {
            return http(status)
          }
        default: break
        }
      }
      if let response = current.userInfo.values.compactMap({ $0 as? HTTPURLResponse }).first {
        return http(response.statusCode)
      }
      if current.domain == NSURLErrorDomain {
        let kind: Kind
        switch URLError.Code(rawValue: current.code) {
        case .timedOut: kind = .timeout
        case .cannotFindHost, .dnsLookupFailed: kind = .dns
        case .cannotConnectToHost, .networkConnectionLost: kind = .unreachable
        case .notConnectedToInternet: kind = .offline
        case .userAuthenticationRequired, .noPermissionsToReadFile, .dataNotAllowed:
          kind = .restricted
        case .secureConnectionFailed, .serverCertificateHasBadDate,
          .serverCertificateUntrusted, .serverCertificateHasUnknownRoot,
          .serverCertificateNotYetValid, .clientCertificateRejected,
          .clientCertificateRequired, .appTransportSecurityRequiresSecureConnection:
          kind = .tls
        default: kind = .unknown
        }
        return Self(kind: kind, code: "URL \(current.code)")
      }
      cause = current.userInfo[NSUnderlyingErrorKey] as? NSError
    }
    return result
  }

  static func http(_ status: Int) -> Self {
    let kind: Kind
    switch status {
    case 401, 403, 407, 451: kind = .restricted
    case 408, 504: kind = .timeout
    case 500...599: kind = .server
    default: kind = .unknown
    }
    return Self(kind: kind, code: "HTTP \(status)")
  }

  var message: String {
    switch kind {
    case .timeout: return tr("连接更新服务器超时", "The update server took too long to respond")
    case .offline: return tr("当前没有网络连接", "You’re offline")
    case .dns: return tr("无法解析更新服务器地址", "Couldn’t resolve the update server address")
    case .unreachable: return tr("无法连接更新服务器", "Couldn’t connect to the update server")
    case .restricted: return tr("访问更新服务器受限", "Access to the update server is restricted")
    case .tls: return tr("无法建立安全连接", "Couldn’t establish a secure connection")
    case .invalidFeed: return tr("更新清单无效或签名校验失败", "Invalid update feed or signature")
    case .server: return tr("更新服务暂时不可用", "The update service is temporarily unavailable")
    case .unknown: return tr("无法获取更新信息", "Couldn’t retrieve update information")
    }
  }

  var advice: String {
    switch kind {
    case .offline:
      return tr("连接网络后再试。", "Reconnect to the internet and try again.")
    case .invalidFeed:
      return tr("已停止更新。请稍后重试。如果问题持续，请联系开发者。",
        "The update was stopped. Try again later or contact the developer if this persists.")
    case .tls, .restricted:
      return tr("请联系网络管理员，确认 Shot42 可以安全访问以下地址。",
        "Ask your network administrator to check secure access to the hosts below for Shot42.")
    default:
      return tr("暂时无法确认是否有新版。请稍后重试。若使用公司网络，可将以下信息交给网络管理员。",
        "Couldn’t determine if an update is available. Try again later or share these details with your network administrator.")
    }
  }
}
