import Foundation

struct RenderedReference {
  let file: URL
  let fragment: String?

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

  static func isRelative(_ raw: String) -> Bool {
    let absolute = "^([A-Za-z][A-Za-z0-9+.-]*:|[/\\\\]{2})"
    return raw.range(of: absolute, options: .regularExpression) == nil
  }

  static func root(of document: URL) -> String {
    GitWorktreeRoot.root(of: document.deletingLastPathComponent().path)
  }
}
