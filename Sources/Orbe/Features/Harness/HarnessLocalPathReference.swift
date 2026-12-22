import Foundation

/// 文字列から読んだローカルパスと行指定。パスが実在するとは限らない。
struct HarnessLocalPathReference: Equatable, Sendable {
  let path: String
  let lines: UntrustedLink.LineTarget?

  /// 末尾の行指定（`:12`・`:12:5`・`:12-20`・`#L12`・`#L12-L20`）を 1 つだけ外す。行指定として読めなければ全体がパス。
  static func parse(_ text: String) -> HarnessLocalPathReference? {
    guard !text.isEmpty else { return nil }
    if let hash = text.lastIndex(of: "#"), hash > text.startIndex,
      let lines = UntrustedLink.LineTarget.parse(String(text[text.index(after: hash)...]))
    {
      return HarnessLocalPathReference(path: String(text[..<hash]), lines: lines)
    }
    if let match = text.wholeMatch(of: #/(.+?):(\d+)(?:-(\d+)|:\d+)?/#),
      let lines = lineTarget(from: match.2, to: match.3)
    {
      return HarnessLocalPathReference(path: String(match.1), lines: lines)
    }
    return HarnessLocalPathReference(path: text, lines: nil)
  }

  /// 1 起算の行指定。0・先頭ゼロ・逆順の範囲は `nil`。
  static func lineTarget(from start: Substring, to end: Substring?) -> UntrustedLink.LineTarget? {
    .parse(end.map { "L\(start)-L\($0)" } ?? "L\(start)")
  }

  /// 絶対パス。相対パスは `cwd` 基準で、`cwd` が空なら `nil`。
  static func absolutePath(_ path: String, cwd: String) -> String? {
    if path.hasPrefix("/") { return path }
    if path.hasPrefix("~/") { return NSHomeDirectory() + path.dropFirst() }
    guard !path.isEmpty, !cwd.isEmpty else { return nil }
    return (cwd as NSString).appendingPathComponent(path)
  }

  /// 実在を確かめる絶対パスの候補（優先順）。相対パスは `cwd` 基準、worktree の根基準の順。
  static func candidates(path: String, cwd: String, worktreeRoot: String) -> [String] {
    var result: [String] = []
    for base in [cwd, worktreeRoot] {
      guard let candidate = absolutePath(path, cwd: base), !result.contains(candidate) else {
        continue
      }
      result.append(candidate)
    }
    return result
  }
}
