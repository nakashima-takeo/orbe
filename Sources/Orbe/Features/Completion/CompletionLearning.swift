import Foundation

struct LearningEntry: Codable, Equatable {
  var count: Int
  var lastUsed: Double
}

struct LearningStore: Codable, Equatable {
  static let currentVersion = 2

  var version: Int
  var entries: [String: LearningEntry]

  static let empty = LearningStore(version: currentVersion, entries: [:])
}

final class CompletionLearning {
  static let shared = CompletionLearning()

  static var fileURLOverride: URL?

  static let halfLife: Double = 14 * 24 * 60 * 60
  static let maxEntries = 2000
  static let separator = "\u{1f}"

  private var store: LearningStore

  private init() { store = Self.load() }

  func record(scopes: LearningScopes, candidate: String, type: String?, now: Double) {
    guard
      let updated = Self.record(
        scopes: scopes, candidate: candidate, type: type, now: now, into: store)
    else { return }
    store = updated
    Self.save(store)
  }

  func rank(_ choices: [CompletionChoice], query: String, scopes: LearningScopes, now: Double)
    -> [CompletionChoice]
  {
    Self.rank(choices, query: query, scopes: scopes, store: store, now: now)
  }

  struct LearningScopes: Equatable {
    let staticScope: String
    let dynamicScope: String
  }

  static func scopes(commandPath: [String]) -> LearningScopes {
    let path = commandPath.map { $0.lowercased() }
    return LearningScopes(
      staticScope: path.joined(separator: " "), dynamicScope: path.first ?? "")
  }

  static func scope(for type: String?, in scopes: LearningScopes) -> String {
    (type == "subcommand" || type == "option") ? scopes.staticScope : scopes.dynamicScope
  }

  private static let excludedCandidates: Set<String> = ["../", "./", "..", "."]

  static func record(
    scopes: LearningScopes, candidate: String, type: String?, now: Double, into store: LearningStore
  ) -> LearningStore? {
    guard !excludedCandidates.contains(candidate) else { return nil }
    var next = store
    let key = scope(for: type, in: scopes) + separator + candidate
    var entry = next.entries[key] ?? LearningEntry(count: 0, lastUsed: now)
    entry.count += 1
    entry.lastUsed = now
    next.entries[key] = entry
    while next.entries.count > maxEntries {
      guard
        let victim = next.entries
          .filter({ $0.key != key })
          .min(by: { score($0.value, now: now) < score($1.value, now: now) })?.key
      else { break }
      next.entries.removeValue(forKey: victim)
    }
    return next
  }

  static func score(_ e: LearningEntry, now: Double) -> Double {
    Double(e.count) * exp(-log(2.0) * (now - e.lastUsed) / halfLife)
  }

  static func matchQuality(_ name: String, _ query: String) -> Int {
    guard !query.isEmpty else { return 0 }
    var n = name.lowercased()
    if n.hasSuffix("/") { n.removeLast() }
    let p = query.lowercased()
    if n == p { return 2 }
    if n.hasPrefix(p) { return 1 }
    return 0
  }

  private struct Ranked {
    let matchQuality: Int
    let learnedScore: Double
    let origIndex: Int
    let choice: CompletionChoice
  }

  static func rank(
    _ choices: [CompletionChoice], query: String, scopes: LearningScopes, store: LearningStore,
    now: Double
  ) -> [CompletionChoice] {
    choices.enumerated()
      .map { index, choice -> Ranked in
        let learned =
          store.entries[scope(for: choice.type, in: scopes) + separator + choice.value]
          .map { score($0, now: now) } ?? 0
        return Ranked(
          matchQuality: matchQuality(choice.value, query), learnedScore: learned,
          origIndex: index, choice: choice)
      }
      .sorted { a, b in
        if a.matchQuality != b.matchQuality { return a.matchQuality > b.matchQuality }
        if a.learnedScore != b.learnedScore { return a.learnedScore > b.learnedScore }
        return a.origIndex < b.origIndex
      }
      .map(\.choice)
  }

  static var fileURL: URL? {
    if let override = fileURLOverride { return override }
    return StateDir.base()?.appendingPathComponent("completion-learning.json")
  }

  static func load() -> LearningStore {
    guard let url = fileURL, let data = try? Data(contentsOf: url),
      let file = try? JSONDecoder().decode(LearningStore.self, from: data),
      file.version == LearningStore.currentVersion
    else { return .empty }
    return file
  }

  static func save(_ store: LearningStore) {
    guard let url = fileURL else { return }
    let enc = JSONEncoder()
    enc.outputFormatting = [.prettyPrinted, .sortedKeys]
    guard let data = try? enc.encode(store) else { return }
    try? data.write(to: url, options: .atomic)
  }
}
