import Foundation

/// 共通 URL ルータの呼び出し元種別。
enum BrowserURLRouteSource: Equatable, Sendable {
  case terminal(forceExternal: Bool)
  case browser
}

/// 共通 URL ルータの振り分け結果。
enum BrowserURLRouteDecision: Equatable, Sendable {
  case inApp(URL)
  case externalDirect(URL, host: String)
  case externalWithCard(URL, host: String)
}

/// 端末リンククリック・ブラウザ明示遷移・WebKit ページ内遷移で共有する HTTP(S) URL 振り分け純関数。
enum BrowserURLRouter {
  static func route(
    url: URL,
    source: BrowserURLRouteSource,
    externalHosts: Set<String>,
    bypassedHosts: Set<String> = []
  ) -> BrowserURLRouteDecision? {
    guard let host = BrowserURLInput.normalizedHost(for: url) else { return nil }
    switch source {
    case .terminal(let forceExternal):
      if forceExternal || externalHosts.contains(host) {
        return .externalDirect(url, host: host)
      }
      return .inApp(url)
    case .browser:
      if bypassedHosts.contains(host) {
        return .inApp(url)
      }
      if externalHosts.contains(host) {
        return .externalWithCard(url, host: host)
      }
      return .inApp(url)
    }
  }
}
