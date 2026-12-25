import Foundation

enum TabTitle {
  static let fallback = "Terminal"

  static func compactPath(_ path: String) -> String {
    let absolute = path.hasPrefix("/")
    let comps = path.split(separator: "/").map(String.init)
    guard !comps.isEmpty else { return path }
    let last = comps.count - 1
    let parts = comps.enumerated().map { i, c -> String in
      if i == last { return c }
      if c.hasPrefix("."), c.count > 1 { return String(c.prefix(2)) }
      return String(c.prefix(1))
    }
    return (absolute ? "/" : "") + parts.joined(separator: "/")
  }

  static func derive(pwd: String, root: String?) -> String {
    let p = trimSlash(pwd)
    if let root, !root.isEmpty {
      let r = trimSlash(root)
      if p == r || p.hasPrefix(r + "/") {
        let base = (r as NSString).lastPathComponent
        return compactPath(base + p.dropFirst(r.count))
      }
    }
    return compactPath((p as NSString).abbreviatingWithTildeInPath)
  }

  private static func trimSlash(_ s: String) -> String {
    s.count > 1 && s.hasSuffix("/") ? String(s.dropLast()) : s
  }
}
