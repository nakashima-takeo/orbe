import Foundation

/// 文書に相対で書かれた行き先（リンク・画像）が指すファイル。先頭が `/` なら文書の属する作業ツリーのルートから、ほかは文書の
/// フォルダから辿る。`?` から後ろは落とす。
struct RenderedReference {
  let file: URL
  /// `#` より後ろ（書かれたまま。無ければ nil）。
  let fragment: String?

  /// スキームか host を持つ行き先と、パスの無い行き先は nil。
  init?(_ raw: String, from document: URL) {
    guard Self.isRelative(raw) else { return nil }
    let parts = raw.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
    let written = parts[0].prefix { $0 != "?" }
    guard !written.isEmpty, let path = String(written).removingPercentEncoding,
      !path.contains("\0")
    else { return nil }
    let base =
      path.hasPrefix("/") ? Self.root(of: document) : document.deletingLastPathComponent().path
    file = URL(fileURLWithPath: base + "/" + path).standardizedFileURL
    fragment = parts.count > 1 ? String(parts[1]) : nil
  }

  /// 行き先 `raw` が、スキームも host も持たないか。
  static func isRelative(_ raw: String) -> Bool {
    let absolute = "^([A-Za-z][A-Za-z0-9+.-]*:|[/\\\\]{2})"
    return raw.range(of: absolute, options: .regularExpression) == nil
  }

  /// 文書の属する作業ツリーのルート（git の外なら文書のフォルダ）。
  static func root(of document: URL) -> String {
    GitWorktreeRoot.root(of: document.deletingLastPathComponent().path)
  }
}
