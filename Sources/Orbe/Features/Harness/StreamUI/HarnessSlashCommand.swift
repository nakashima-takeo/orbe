import Foundation

struct HarnessSlashCandidate: Identifiable, Equatable, Sendable {
  enum Kind: Equatable, Sendable {
    case command
    case skill(source: HarnessRoleSource, overridesUser: Bool)
    case cliCommand(HarnessAgentKind)
  }

  let name: String
  let description: String
  let kind: Kind

  var id: String { name }
}

enum HarnessSlashModelCommand: Equatable {
  case openPalette
  case setModel(String)
}

enum HarnessSlashCommandParser {
  static func parseModelCommand(_ raw: String) -> HarnessSlashModelCommand? {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard trimmed.hasPrefix("/model") else { return nil }
    let rest = trimmed.dropFirst("/model".count)
    guard let first = rest.first else { return .openPalette }
    guard first.isWhitespace else { return nil }
    return .setModel(rest.trimmingCharacters(in: .whitespacesAndNewlines))
  }
}
