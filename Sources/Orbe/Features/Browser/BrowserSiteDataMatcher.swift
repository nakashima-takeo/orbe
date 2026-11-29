import Foundation

/// サイトデータ消去用のホスト正規化と WebKit レコード・RFC 6265 Cookie 照合器。
/// 表示倍率用のポート付きキー（`BrowserURLInput.siteHostKey`）とは意図的に分離し、
/// ポート無し・小文字・IPv6 非括弧・先頭／末尾ドット除去と親ドメイン境界一致で照合する。
enum BrowserSiteDataMatcher {
  /// HTTP(S) URL からサイトデータ消去用の正規化ホスト（ポート無し・小文字・IPv6 角括弧なし）を抽出する。
  static func targetHost(for url: URL?) -> String? {
    guard let url, BrowserURLInput.isValidHTTPNavigationURL(url), let host = url.host else {
      return nil
    }
    let normalized = normalizeDomain(host)
    return normalized.isEmpty ? nil : normalized
  }

  /// ドメイン／ホスト表記を小文字・IPv6 角括弧除去・先頭および末尾ドット除去へ正規化する。
  static func normalizeDomain(_ raw: String) -> String {
    var value = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    if value.hasPrefix("["), value.hasSuffix("]"), value.count >= 2 {
      value = String(value.dropFirst().dropLast())
    }
    while value.hasPrefix(".") { value.removeFirst() }
    while value.hasSuffix(".") { value.removeLast() }
    return value
  }

  /// `WKWebsiteDataRecord.displayName` が対象ホストと一致するか（完全一致または親・子ドメイン境界一致）。
  static func matchesRecordDisplayName(_ displayName: String, targetHost: String) -> Bool {
    let record = normalizeDomain(displayName)
    let target = normalizeDomain(targetHost)
    guard !record.isEmpty, !target.isEmpty else { return false }
    if target == record { return true }
    return target.hasSuffix(".\(record)") || record.hasSuffix(".\(target)")
  }

  /// `HTTPCookie.domain`（先頭ドット付き親ドメイン含む）が対象ホストに適用されるか。
  static func matchesCookieDomain(_ cookieDomain: String, targetHost: String) -> Bool {
    let domain = normalizeDomain(cookieDomain)
    let target = normalizeDomain(targetHost)
    guard !domain.isEmpty, !target.isEmpty else { return false }
    if target == domain { return true }
    return target.hasSuffix(".\(domain)")
  }
}
