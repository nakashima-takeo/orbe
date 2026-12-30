import Foundation

enum BranchParser {
  private enum LocalField: String, CaseIterable {
    case name = "refname:lstrip=2"
    case relativeDate = "committerdate:relative"
    case upstreamRef = "upstream"
    case upstreamRemote = "upstream:remotename"
    case upstreamRemoteRef = "upstream:remoteref"
    case upstreamTrack = "upstream:track"
    case pushRemote = "push:remotename"
    case oid = "objectname"
  }

  private enum RemoteField: String, CaseIterable {
    case name = "refname:lstrip=2"
    case relativeDate = "committerdate:relative"
    case author = "authorname"
    case symref = "symref"
  }

  static let localFormat = format(LocalField.self)
  static let remoteFormat = format(RemoteField.self)

  static func parseLocal(_ text: String) -> [GitBranch] {
    records(text, LocalField.self).compactMap { record in
      guard let name = record[.name] else { return nil }
      let upstream = record[.upstreamRef].map { ref in
        GitUpstream(
          short: shortUpstream(ref), ref: ref, remote: record[.upstreamRemote] ?? "",
          remoteRef: record[.upstreamRemoteRef] ?? "", track: parseTrack(record[.upstreamTrack]))
      }
      return GitBranch(
        name: name, relativeDate: record[.relativeDate] ?? "", upstream: upstream,
        pushRemote: record[.pushRemote], oid: record[.oid])
    }
  }

  static func parseRemote(_ text: String, remotes: some Collection<String>) -> [GitRemoteBranch] {
    records(text, RemoteField.self).compactMap { record in
      guard record[.symref] == nil, let name = record[.name],
        let ref = GitRemoteBranchRef.matching(name, in: remotes), ref.branch != "HEAD"
      else { return nil }
      let date = record[.relativeDate] ?? ""
      let combined: String
      if let author = record[.author] {
        combined = date.isEmpty ? author : "\(author) · \(date)"
      } else {
        combined = date
      }
      return GitRemoteBranch(ref: ref, relativeDate: combined)
    }
  }

  private static func shortUpstream(_ ref: String) -> String {
    for prefix in ["refs/remotes/", "refs/heads/"] {
      if let stripped = GitRemoteBranchRef.droppingPrefix(prefix, from: ref), !stripped.isEmpty {
        return stripped
      }
    }
    return ref
  }

  private static func parseTrack(_ text: String?) -> GitUpstreamTrack? {
    guard let text else { return nil }
    if text == "[gone]" { return .gone }
    return .counts(ahead: count("ahead ", in: text), behind: count("behind ", in: text))
  }

  private static func count(_ label: String, in text: String) -> Int {
    guard let range = text.range(of: label) else { return 0 }
    return Int(text[range.upperBound...].prefix { $0.isNumber }) ?? 0
  }

  private static func format<Field: RawRepresentable & CaseIterable>(_: Field.Type) -> String
  where Field.RawValue == String {
    Field.allCases.map { "%(\($0.rawValue))" }.joined(separator: "%00")
  }

  private static func records<Field: CaseIterable & Equatable>(_ text: String, _: Field.Type)
    -> [Record<Field>]
  {
    text.unicodeScalars.split(separator: "\n").map {
      Record(
        values: Substring($0).split(separator: "\0", omittingEmptySubsequences: false)
          .map(String.init))
    }
  }

  private struct Record<Field: CaseIterable & Equatable> {
    let values: [String]

    subscript(_ field: Field) -> String? {
      guard let i = Array(Field.allCases).firstIndex(of: field), i < values.count,
        !values[i].isEmpty
      else { return nil }
      return values[i]
    }
  }
}
