import Foundation

/// 文字列から読んだローカルパスと、そのファイルの中の見せる所。パスが実在するとは限らない。
struct HarnessLocalPathReference: Equatable, Sendable {
  let path: String
  let position: HarnessFileOpenRequest.Position?

  /// 人が開く先として選べる文字列を読む。末尾の行指定は、人が指した行にする。
  static func parse(_ text: String) -> HarnessLocalPathReference? {
    guard !text.isEmpty else { return nil }
    let (path, lines) = split(text)
    return HarnessLocalPathReference(path: path, position: lines.map { .pointed(.file($0)) })
  }

  /// 末尾の行指定（`:12`・`:12:5`・`:12-20`・`#L12`・`#L12-L20`）を 1 つだけ外す。行指定として読めなければ全体がパス。
  static func split(_ text: String) -> (path: String, lines: UntrustedLink.LineTarget?) {
    if let hash = text.lastIndex(of: "#"), hash > text.startIndex,
      let lines = UntrustedLink.LineTarget.parse(String(text[text.index(after: hash)...]))
    {
      return (String(text[..<hash]), lines)
    }
    return splitColonSuffix(text) ?? (text, nil)
  }

  /// 末尾の `:12`・`:12:5`・`:12-20` を外す。
  private static func splitColonSuffix(
    _ text: String
  ) -> (path: String, lines: UntrustedLink.LineTarget?)? {
    guard let colon = text.lastIndex(of: ":"), colon > text.startIndex else { return nil }
    var path = text[..<colon]
    var start = text[text.index(after: colon)...]
    var end: Substring?
    if let dash = start.firstIndex(of: "-") {
      end = start[start.index(after: dash)...]
      start = start[..<dash]
    } else if isDigits(start), let lineColon = path.lastIndex(of: ":"), lineColon > path.startIndex,
      case let line = path[path.index(after: lineColon)...], isDigits(line)
    {
      path = path[..<lineColon]
      start = line
    }
    return lineTarget(from: start, to: end).map { (String(path), $0) }
  }

  private static func isDigits(_ text: Substring) -> Bool {
    !text.isEmpty && text.utf8.allSatisfy { (0x30...0x39).contains($0) }
  }

  /// 1 起算の行指定。数字以外・0・先頭ゼロ・逆順の範囲は `nil`。
  static func lineTarget(from start: Substring, to end: Substring?) -> UntrustedLink.LineTarget? {
    guard let first = UntrustedLink.LineTarget.positiveLineNumber(start) else { return nil }
    guard let end else { return .line(first) }
    guard let last = UntrustedLink.LineTarget.positiveLineNumber(end), first <= last else {
      return nil
    }
    return .range(first...last)
  }

  /// 絶対パス。相対パスは `cwd` 基準で、`cwd` が空なら `nil`。末尾の `/` は、フォルダだけを指すので残す。
  static func absolutePath(_ path: String, cwd: String) -> String? {
    if path.hasPrefix("/") { return path }
    if path.hasPrefix("~/") { return NSHomeDirectory() + path.dropFirst() }
    guard !path.isEmpty, !cwd.isEmpty else { return nil }
    let joined = (cwd as NSString).appendingPathComponent(path)
    return path.hasSuffix("/") && !joined.hasSuffix("/") ? joined + "/" : joined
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
