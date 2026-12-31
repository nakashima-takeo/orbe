import Foundation

struct HarnessPluginRemoteInput: Equatable, Sendable {
  private static let webScheme = "https://"

  let remote: HarnessPluginRemote
  let treePath: [String]

  init?(_ text: String) {
    var url = text.trimmingCharacters(in: .whitespacesAndNewlines)
    let isWeb = url.hasPrefix(Self.webScheme)
    if isWeb { url = String(url.prefix { !"?#".contains($0) }) }
    if url.hasSuffix("/") { url.removeLast() }
    if !url.contains(":") {
      url =
        "\(Self.webScheme)\(HarnessPluginRemote.defaultHost)/\(url)\(url.hasSuffix(".git") ? "" : ".git")"
    }
    var treePath: [String] = []
    let parts = url.split(separator: "/", omittingEmptySubsequences: false)
    if isWeb, parts.count > 6, parts[5] == "tree" {
      let components = parts[6...].map { String($0).removingPercentEncoding }
      treePath = components.compactMap(\.self)
      guard treePath.count == components.count,
        HarnessRegisteredPlugin.isValidSubpath(treePath.joined(separator: "/"))
      else { return nil }
      url = parts[..<5].joined(separator: "/")
    }
    guard let remote = HarnessPluginRemote(url: url) else { return nil }
    self.remote = remote
    self.treePath = treePath
  }
}

struct HarnessPluginRemoteLocation: Equatable, Sendable {
  let remote: HarnessPluginRemote
  let ref: HarnessPluginRef?
  let subpath: String?
  let commit: String
}

struct HarnessPluginRemote: Equatable, Sendable {
  static let defaultHost = "github.com"

  let url: String
  let host: String
  let owner: String
  let repository: String

  init?(url: String) {
    guard url.utf8.allSatisfy({ (0x21...0x7E).contains($0) }),
      let location = Self.split(url),
      let host = Self.host(location),
      let (owner, repository) = Self.repositoryPath(location.path)
    else { return nil }
    self.url = url
    self.host = host.lowercased()
    self.owner = owner
    self.repository = repository
  }

  var displayName: String {
    let name = "\(owner)/\(repository)"
    return host == Self.defaultHost ? name : "\(host)/\(name)"
  }

  func isSameRepository(as other: Self) -> Bool {
    host == other.host && owner.lowercased() == other.owner.lowercased()
      && repository.lowercased() == other.repository.lowercased()
  }

  private struct Location {
    let authority: Substring
    let path: Substring
    let allowsUser: Bool
    let allowsPort: Bool
  }

  private static func split(_ url: String) -> Location? {
    for (scheme, allowsUser) in [("https://", false), ("ssh://", true)]
    where url.hasPrefix(scheme) {
      let rest = url.dropFirst(scheme.count)
      guard let slash = rest.firstIndex(of: "/") else { return nil }
      return Location(
        authority: rest[..<slash], path: rest[rest.index(after: slash)...], allowsUser: allowsUser,
        allowsPort: true)
    }
    guard let colon = url.firstIndex(of: ":") else { return nil }
    return Location(
      authority: url[..<colon], path: url[url.index(after: colon)...], allowsUser: true,
      allowsPort: false)
  }

  private static func host(_ location: Location) -> String? {
    var host = location.authority
    if location.allowsUser, let at = host.firstIndex(of: "@") {
      guard isName(host[..<at]) else { return nil }
      host = host[host.index(after: at)...]
    }
    if location.allowsPort, let colon = host.firstIndex(of: ":") {
      let port = host[host.index(after: colon)...]
      guard port.utf8.allSatisfy({ (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0) }),
        UInt16(port) != nil
      else { return nil }
      host = host[..<colon]
    }
    return isName(host) ? String(host) : nil
  }

  private static func repositoryPath(_ path: Substring) -> (owner: String, repository: String)? {
    let components = path.split(separator: "/", omittingEmptySubsequences: false)
    guard components.count == 2, isName(components[0]) else { return nil }
    let last = components[1]
    let repository = last.hasSuffix(".git") ? last.dropLast(4) : last
    guard isName(repository) else { return nil }
    return (String(components[0]), String(repository))
  }

  private static func isName(_ text: Substring) -> Bool {
    guard let first = text.utf8.first, first != UInt8(ascii: "-"), text != ".", text != ".." else {
      return false
    }
    return text.utf8.allSatisfy {
      switch $0 {
      case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "A")...UInt8(ascii: "Z"),
        UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "."), UInt8(ascii: "-"),
        UInt8(ascii: "_"):
        true
      default: false
      }
    }
  }
}

enum HarnessPluginRef: Equatable, Sendable {
  case name(String)
  case commit(String)

  init?(_ text: String) {
    if Self.isCommit(text) {
      self = .commit(text)
    } else if Self.isName(text) {
      self = .name(text)
    } else {
      return nil
    }
  }

  var text: String {
    switch self {
    case .name(let name): name
    case .commit(let commit): commit
    }
  }

  var shortName: String? {
    guard case .name(let name) = self else { return nil }
    return name.split(separator: "/", maxSplits: 2).last.map(String.init)
  }

  static func isCommit(_ text: String) -> Bool {
    [40, 64].contains(text.utf8.count)
      && text.utf8.allSatisfy {
        (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0)
          || (UInt8(ascii: "a")...UInt8(ascii: "f")).contains($0)
      }
  }

  private static func isName(_ text: String) -> Bool {
    let prefixes = ["refs/heads/", "refs/tags/"]
    return prefixes.contains { text.hasPrefix($0) && text.utf8.count > $0.utf8.count }
      && !HarnessIdentifier.containsForbiddenScalarCharacter(text)
      && !text.unicodeScalars.contains { "\n\t ".unicodeScalars.contains($0) }
  }
}
