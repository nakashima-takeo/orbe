import Foundation

struct HarnessSlashCandidate: Identifiable, Equatable, Sendable {
  enum Kind: Equatable, Sendable {
    case command
    case skill(source: HarnessExtensionSource, overridesUser: Bool)
    case cliCommand(HarnessAgentKind)
  }

  let name: String
  let description: String
  let kind: Kind

  var id: String { name }

  static let modelCommandName = "model"

  static func matching(
    query: String, includesModel: Bool, skills: [Self]?,
    source: HarnessStreamModel.CLICommandSource?
  ) -> [Self] {
    let model = includesModel ? [Self(name: modelCommandName, description: "", kind: .command)] : []
    let cli = cliSlashCandidates(query: query, skills: skills, source: source)
    let all = model + (skills ?? []) + cli.listed
    guard !query.isEmpty else { return all }
    let matching = all.filter { $0.name.lowercased().contains(query) }
    return cli.hiddenWithFullName
      + matching.filter { $0.name.lowercased().hasPrefix(query) }
      + matching.filter { !$0.name.lowercased().hasPrefix(query) }
  }

  private static func cliSlashCandidates(
    query: String, skills: [Self]?, source: HarnessStreamModel.CLICommandSource?
  ) -> (listed: [HarnessSlashCandidate], hiddenWithFullName: [HarnessSlashCandidate]) {
    guard let skills, let source else { return ([], []) }
    let orbeNames = Set(skills.map(\.name)).union([Self.modelCommandName])
    let commands = source.commands.filter { !orbeNames.contains($0.name) }
    let candidate = { (command: HarnessCLICommand) in
      HarnessSlashCandidate(
        name: command.name, description: command.description, kind: .cliCommand(source.kind))
    }
    return (
      commands.filter { !$0.isHidden }.map(candidate),
      commands.filter { $0.isHidden && $0.name.lowercased() == query }.map(candidate)
    )
  }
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
