import Foundation

/// サイトデータ消去用のホスト正規化と WebKit レコード・RFC 6265 Cookie 照合器。
/// 表示倍率用のポート付きキー（`BrowserURLInput.siteHostKey`）とは分離し、
/// ポート無し・小文字・IPv6 非括弧・単一末尾ドット除去のドメイン表記で照合する。
enum BrowserSiteDataMatcher {
  /// HTTP(S) URL からサイトデータ消去用の正規化ホスト（ポート無し・小文字・IPv6 角括弧なし）を抽出する。
  static func targetHost(for url: URL?) -> String? {
    BrowserURLInput.normalizedHost(for: url)
  }

  /// ドメイン／ホスト表記を小文字・IPv6 角括弧除去・単一末尾ドット除去へ正規化する。
  static func normalizeDomain(_ raw: String) -> String {
    BrowserURLInput.normalizeDomain(raw)
  }

  /// `WKWebsiteDataRecord.displayName` が対象ホストと一致するか（完全一致、または複数ラベル親ドメインの境界一致）。
  static func matchesRecordDisplayName(_ displayName: String, targetHost: String) -> Bool {
    let record = normalizeDomain(displayName)
    let target = normalizeDomain(targetHost)
    guard !record.isEmpty, !target.isEmpty else { return false }
    if target == record { return true }
    if record.contains("."), target.hasSuffix(".\(record)") { return true }
    if target.contains("."), record.hasSuffix(".\(target)") { return true }
    return false
  }

  /// `HTTPCookie.domain` が対象ホストに適用されるか。
  /// 先頭ドット付きのドメイン Cookie は複数ラベル親ドメインの境界一致を許可し、
  /// 先頭ドットなしのホスト専用 Cookie は完全一致のみ対象とする。
  static func matchesCookieDomain(_ cookieDomain: String, targetHost: String) -> Bool {
    let isDomainCookie = cookieDomain.hasPrefix(".")
    let stripped = isDomainCookie ? String(cookieDomain.dropFirst()) : cookieDomain
    let domain = normalizeDomain(stripped)
    let target = normalizeDomain(targetHost)
    guard !domain.isEmpty, !target.isEmpty else { return false }
    if isDomainCookie, domain.contains(":") { return false }
    if target == domain { return true }
    guard isDomainCookie, domain.contains(".") else { return false }
    return target.hasSuffix(".\(domain)")
  }
}
