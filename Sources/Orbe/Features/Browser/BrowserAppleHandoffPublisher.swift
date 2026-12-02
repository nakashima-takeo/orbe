import Darwin
import Foundation

/// Apple Handoff 公開判定への単一入力（確定済みページのみ。未到達 URL は含めない）。
struct BrowserAppleHandoffPageContext: Equatable, Sendable {
  let url: URL
  let isLocalHTML: Bool
  let title: String
}

/// Apple Handoff（`NSUserActivityTypeBrowsingWeb`）として OS へ公開する正規化済みペイロード。
struct BrowserAppleHandoffActivityPayload: Equatable, Sendable {
  let url: URL
  let title: String?
}

/// Apple Handoff 公開可否・ペイロード導出およびローカル専用ホスト判定の純粋関数。
enum BrowserAppleHandoffActivityPolicy {
  static func resolve(
    isWindowKey: Bool,
    hasOverlay: Bool,
    isBrowserOpen: Bool,
    isBrowserPeeking: Bool,
    pageContext: BrowserAppleHandoffPageContext?
  ) -> BrowserAppleHandoffActivityPayload? {
    guard isWindowKey, !hasOverlay, isBrowserOpen, !isBrowserPeeking,
      let page = pageContext,
      !page.isLocalHTML,
      page.url.user(percentEncoded: true) == nil,
      page.url.password(percentEncoded: true) == nil,
      let host = BrowserURLInput.normalizedHost(for: page.url),
      !isLocalOnlyHost(host)
    else { return nil }
    let sanitizedTitle = BrowserTabDisplay.sanitizeTitle(page.title)
    return BrowserAppleHandoffActivityPayload(
      url: page.url,
      title: sanitizedTitle.isEmpty ? nil : sanitizedTitle)
  }

  /// 他デバイスから到達不能なローカル専用ホスト（`localhost`・`*.localhost`・`local`・`*.local`・loopback・
  /// `0.0.0.0/8`・リンクローカル・ゾーン識別子付き IPv6）を判定する。
  static func isLocalOnlyHost(_ rawHost: String) -> Bool {
    let normalized = BrowserURLInput.normalizeDomain(rawHost)
    guard !normalized.isEmpty else { return true }
    if normalized.contains("%") {
      return true
    }
    if normalized == "localhost" || normalized.hasSuffix(".localhost")
      || normalized == "local" || normalized.hasSuffix(".local")
    {
      return true
    }
    var ipv4 = in_addr()
    if normalized.withCString({ inet_pton(AF_INET, $0, &ipv4) }) == 1 {
      let addr = UInt32(bigEndian: ipv4.s_addr)
      return (addr & 0xFF00_0000) == 0x0000_0000
        || (addr & 0xFF00_0000) == 0x7F00_0000
        || (addr & 0xFFFF_0000) == 0xA9FE_0000
    }
    var ipv6 = in6_addr()
    if normalized.withCString({ inet_pton(AF_INET6, $0, &ipv6) }) == 1 {
      let bytes = withUnsafeBytes(of: &ipv6) { Array($0) }
      let isUnspecified = bytes.allSatisfy { $0 == 0 }
      let isLoopback = bytes[0..<15].allSatisfy { $0 == 0 } && bytes[15] == 1
      let isLinkLocal = bytes[0] == 0xFE && (bytes[1] & 0xC0) == 0x80
      if isUnspecified || isLoopback || isLinkLocal {
        return true
      }
      let isIPv4Mapped =
        bytes[0..<10].allSatisfy { $0 == 0 } && bytes[10] == 0xFF && bytes[11] == 0xFF
      if isIPv4Mapped {
        let isMappedThisNet = bytes[12] == 0
        let isMappedLoopback = bytes[12] == 127
        let isMappedLinkLocal = bytes[12] == 169 && bytes[13] == 254
        return isMappedThisNet || isMappedLoopback || isMappedLinkLocal
      }
      return false
    }
    return false
  }
}

/// ブラウザの現在ページを Apple Handoff へ公開・取り下げする状態管理付き窓口。
@MainActor
protocol BrowserAppleHandoffPublishing: AnyObject {
  func update(_ payload: BrowserAppleHandoffActivityPayload?)
  func invalidate()
}

/// 本番実装とテスト隔離フェイクを切り替える生成入口。
@MainActor
enum BrowserAppleHandoffPublisher {
  nonisolated(unsafe) static var makeOverride: (@MainActor () -> BrowserAppleHandoffPublishing)?

  static func make() -> BrowserAppleHandoffPublishing {
    makeOverride?() ?? SystemBrowserAppleHandoffPublisher()
  }
}

/// `NSUserActivity(activityType: NSUserActivityTypeBrowsingWeb)` を強参照管理する本番公開窓口。
/// 隔離起動（`StateDir.isIsolated`）では OS 側への公開を一切行わない。
@MainActor
final class SystemBrowserAppleHandoffPublisher: BrowserAppleHandoffPublishing {
  private let isIsolated: () -> Bool
  private let activate: (NSUserActivity) -> Void
  nonisolated(unsafe) private var activity: NSUserActivity?
  private(set) var currentPayload: BrowserAppleHandoffActivityPayload?

  var currentActivity: NSUserActivity? { activity }

  init(
    isIsolated: @escaping () -> Bool = { StateDir.isIsolated },
    activate: @escaping (NSUserActivity) -> Void = { $0.becomeCurrent() }
  ) {
    self.isIsolated = isIsolated
    self.activate = activate
  }

  deinit {
    activity?.invalidate()
  }

  func update(_ payload: BrowserAppleHandoffActivityPayload?) {
    guard !isIsolated(), let payload else {
      invalidate()
      return
    }
    if currentPayload == payload {
      return
    }
    if let existing = activity, currentPayload?.url == payload.url {
      existing.title = payload.title
      existing.needsSave = true
      currentPayload = payload
      return
    }
    activity?.invalidate()
    let next = NSUserActivity(activityType: NSUserActivityTypeBrowsingWeb)
    next.webpageURL = payload.url
    next.title = payload.title
    next.isEligibleForHandoff = true
    next.isEligibleForSearch = false
    next.isEligibleForPublicIndexing = false
    activity = next
    currentPayload = payload
    activate(next)
  }

  func invalidate() {
    activity?.invalidate()
    activity = nil
    currentPayload = nil
  }
}
