import Darwin
import Foundation

/// Apple Handoff 公開判定への単一入力（確定済みページのみ。未到達 URL は含めない）。
struct BrowserHandoffPageContext: Equatable, Sendable {
  let url: URL
  let isLocalHTML: Bool
  let title: String
}

/// Apple Handoff（`NSUserActivityTypeBrowsingWeb`）として OS へ公開する正規化済みペイロード。
struct BrowserHandoffActivityPayload: Equatable, Sendable {
  let url: URL
  let title: String?
}

/// Apple Handoff 公開可否・ペイロード導出およびローカル専用ホスト判定の純粋関数。
enum BrowserHandoffActivityPolicy {
  static func resolve(
    isWindowKey: Bool,
    hasOverlay: Bool,
    isBrowserOpen: Bool,
    isBrowserPeeking: Bool,
    pageContext: BrowserHandoffPageContext?
  ) -> BrowserHandoffActivityPayload? {
    guard isWindowKey, !hasOverlay, isBrowserOpen, !isBrowserPeeking,
      let page = pageContext,
      !page.isLocalHTML,
      BrowserURLInput.isValidHTTPNavigationURL(page.url),
      page.url.user == nil,
      page.url.password == nil,
      let host = BrowserURLInput.normalizedHost(for: page.url),
      !isLocalOnlyHost(host)
    else { return nil }
    let sanitizedTitle = BrowserTabDisplay.sanitizeTitle(page.title)
    return BrowserHandoffActivityPayload(
      url: page.url,
      title: sanitizedTitle.isEmpty ? nil : sanitizedTitle)
  }

  /// 他デバイスから到達不能なローカル専用ホスト（`localhost`・`*.localhost`・`local`・`*.local`・loopback・unspecified）を判定する。
  static func isLocalOnlyHost(_ rawHost: String) -> Bool {
    let normalized = BrowserURLInput.normalizeDomain(rawHost)
    guard !normalized.isEmpty else { return true }
    let host = normalized.split(separator: "%", maxSplits: 1).first.map(String.init) ?? normalized
    if host == "localhost" || host.hasSuffix(".localhost")
      || host == "local" || host.hasSuffix(".local")
    {
      return true
    }
    var ipv4 = in_addr()
    if host.withCString({ inet_pton(AF_INET, $0, &ipv4) }) == 1 {
      let addr = UInt32(bigEndian: ipv4.s_addr)
      return addr == 0 || (addr & 0xFF00_0000) == 0x7F00_0000
    }
    var ipv6 = in6_addr()
    if host.withCString({ inet_pton(AF_INET6, $0, &ipv6) }) == 1 {
      let bytes = withUnsafeBytes(of: &ipv6) { Array($0) }
      let isUnspecified = bytes.allSatisfy { $0 == 0 }
      let isLoopback = bytes[0..<15].allSatisfy { $0 == 0 } && bytes[15] == 1
      if isUnspecified || isLoopback {
        return true
      }
      let isIPv4Mapped =
        bytes[0..<10].allSatisfy { $0 == 0 } && bytes[10] == 0xFF && bytes[11] == 0xFF
      if isIPv4Mapped {
        let isMappedLoopback = bytes[12] == 127
        let isMappedUnspecified =
          bytes[12] == 0 && bytes[13] == 0 && bytes[14] == 0 && bytes[15] == 0
        return isMappedLoopback || isMappedUnspecified
      }
      return false
    }
    return false
  }
}

/// ブラウザの現在ページを Apple Handoff へ公開・取り下げする状態管理付き窓口。
@MainActor
protocol BrowserHandoffPublishing: AnyObject {
  func update(_ payload: BrowserHandoffActivityPayload?)
  func invalidate()
}

/// 本番実装とテスト隔離フェイクを切り替える生成入口。
@MainActor
enum BrowserHandoffPublisher {
  nonisolated(unsafe) static var makeOverride: (@MainActor () -> BrowserHandoffPublishing)?

  static func make() -> BrowserHandoffPublishing {
    makeOverride?() ?? SystemBrowserHandoffPublisher()
  }
}

/// `NSUserActivity(activityType: NSUserActivityTypeBrowsingWeb)` を強参照管理する本番公開窓口。
/// 隔離起動（`StateDir.isIsolated`）では OS 側への公開を一切行わない。
@MainActor
final class SystemBrowserHandoffPublisher: BrowserHandoffPublishing {
  private let isIsolated: () -> Bool
  private let activate: (NSUserActivity) -> Void
  nonisolated(unsafe) private var activity: NSUserActivity?
  private(set) var currentPayload: BrowserHandoffActivityPayload?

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

  func update(_ payload: BrowserHandoffActivityPayload?) {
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

/// テスト隔離・検証用のインメモリフェイク。OS 側 Handoff へ一切触れず履歴のみ記録する。
@MainActor
final class BrowserHandoffPublisherFake: BrowserHandoffPublishing {
  private(set) var currentPayload: BrowserHandoffActivityPayload?
  private(set) var history: [BrowserHandoffActivityPayload?] = []
  private(set) var invalidateCount = 0

  func update(_ payload: BrowserHandoffActivityPayload?) {
    currentPayload = payload
    history.append(payload)
  }

  func invalidate() {
    currentPayload = nil
    invalidateCount += 1
  }
}
