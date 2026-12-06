import Foundation

/// タブ名 ④派生とタイトル無害化の純粋ロジック（UI・AppKit 非依存）。
enum TabTitle {
  /// タイトルが空のときに出す既定語（タブバーと ⇧⌘T の行が同じ語を使う）。
  static let fallback = "Terminal"
  static let maxSanitizedLength = 256

  /// Bidi 書式文字・制御文字を無害化し、改行・タブ・行/段落区切りを半角スペースへ畳んで上限内へ収めて前後トリムする。
  static func sanitize(_ raw: String, limit: Int = maxSanitizedLength) -> String {
    guard limit > 0, !raw.isEmpty else { return "" }
    let maxScanned = limit.multipliedReportingOverflow(by: 4).overflow ? Int.max : limit * 4
    var result = ""
    let capacityHint = raw.utf8.withContiguousStorageIfAvailable(\.count) ?? raw.utf16.count
    result.reserveCapacity(min(capacityHint, maxScanned))
    var count = 0
    var scanned = 0
    for scalar in raw.unicodeScalars {
      if count >= limit || scanned >= maxScanned { break }
      scanned += 1
      let properties = scalar.properties
      if properties.isBidiControl { continue }
      switch properties.generalCategory {
      case .lineSeparator, .paragraphSeparator:
        if !result.isEmpty {
          result.append(" ")
          count += 1
        }
      case .control:
        if (scalar == "\n" || scalar == "\r" || scalar == "\t") && !result.isEmpty {
          result.append(" ")
          count += 1
        }
      default:
        if result.isEmpty && CharacterSet.whitespacesAndNewlines.contains(scalar) {
          continue
        }
        result.unicodeScalars.append(scalar)
        count += 1
      }
    }
    return result.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  /// fish prompt_pwd 純正: 末尾要素はフル、それ以外は頭1文字、隠しdirはドット+1字、深さ上限なし。
  /// 先頭のスラッシュは保持する（チルダは通常要素として頭1字になる）。
  static func compactPath(_ path: String) -> String {
    let absolute = path.hasPrefix("/")
    let comps = path.split(separator: "/").map(String.init)
    guard !comps.isEmpty else { return path }  // 空文字やスラッシュはそのまま
    let last = comps.count - 1
    let parts = comps.enumerated().map { i, c -> String in
      if i == last { return c }  // 末尾はフル
      // 隠しディレクトリはドット+1字。
      if c.hasPrefix("."), c.count > 1 { return String(c.prefix(2)) }
      return String(c.prefix(1))  // それ以外 → 頭1字
    }
    return (absolute ? "/" : "") + parts.joined(separator: "/")
  }

  /// ④派生。圧縮アンカーを root の親に置き、pwd と root の関係で 2 分岐。
  static func derive(pwd: String, root: String?) -> String {
    let p = trimSlash(pwd)
    if let root, !root.isEmpty {
      let r = trimSlash(root)
      // root 以下 → root の親基準（先頭＝root 名）で compact する。
      if p == r || p.hasPrefix(r + "/") {
        let base = (r as NSString).lastPathComponent
        return compactPath(base + p.dropFirst(r.count))
      }
    }
    // root 外 → ~ 基準 absolute を compact
    return compactPath((p as NSString).abbreviatingWithTildeInPath)
  }

  private static func trimSlash(_ s: String) -> String {
    s.count > 1 && s.hasSuffix("/") ? String(s.dropLast()) : s
  }
}
