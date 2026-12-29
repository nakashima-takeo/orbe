import Foundation

struct HarnessLocalPathReference: Equatable, Sendable {
  let path: String
  let position: HarnessFileOpenRequest.Position?

  static func parse(_ text: String) -> HarnessLocalPathReference? {
    guard !text.isEmpty else { return nil }
    let (path, lines) = split(text)
    return HarnessLocalPathReference(path: path, position: lines.map { .pointed(.file($0)) })
  }

  static func split(_ text: String) -> (path: String, lines: UntrustedLink.LineTarget?) {
    if let hash = text.lastIndex(of: "#"), hash > text.startIndex,
      let lines = UntrustedLink.LineTarget.parse(String(text[text.index(after: hash)...]))
    {
      return (String(text[..<hash]), lines)
    }
    if let split = splitColonSuffix(text) {
      return (split.path, split.lines)
    }
    return (text, nil)
  }

  static func splitColonSuffix(
    _ text: String
  ) -> (path: String, lines: UntrustedLink.LineTarget)? {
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

  static func lineTarget(from start: Substring, to end: Substring?) -> UntrustedLink.LineTarget? {
    guard let first = UntrustedLink.LineTarget.positiveLineNumber(start) else { return nil }
    guard let end else { return .line(first) }
    guard let last = UntrustedLink.LineTarget.positiveLineNumber(end), first <= last else {
      return nil
    }
    return .range(first...last)
  }

  static func absolutePath(_ path: String, cwd: String) -> String? {
    if path.hasPrefix("/") { return path }
    if path.hasPrefix("~/") { return NSHomeDirectory() + path.dropFirst() }
    guard !path.isEmpty, !cwd.isEmpty else { return nil }
    let joined = (cwd as NSString).appendingPathComponent(path)
    return path.hasSuffix("/") && !joined.hasSuffix("/") ? joined + "/" : joined
  }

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
