import Foundation

enum WorktreeQueryKind: Equatable {
  case empty
  case number(String)
  case existing(String)
  case newBranch(String)
  case uncreatable
  case undecided(UndecidedReason)

  enum UndecidedReason: Equatable {
    case gitAnswer
    case remoteFetch
  }
}

enum WorktreeQueryClassifier {
  static func gitCheckName(_ query: String) -> String? {
    let name = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !name.isEmpty, number(name) == nil, !isExcludedByLetters(name) else { return nil }
    return name
  }

  static func classify(
    _ query: String, rules: WorktreeNewBranchRules, gitAnswer: (name: String, isValid: Bool)?
  ) -> WorktreeQueryKind {
    let name = query.trimmingCharacters(in: .whitespacesAndNewlines)
    if name.isEmpty { return .empty }
    if let digits = number(name) { return .number(digits) }
    if rules.takenNames.contains(name) { return .existing(name) }
    if isExcludedByLetters(name) { return .uncreatable }
    guard let gitAnswer, gitAnswer.name == name else { return .undecided(.gitAnswer) }
    guard gitAnswer.isValid, rules.allows(name) else { return .uncreatable }
    guard rules.remoteBranchesLanded else { return .undecided(.remoteFetch) }
    return .newBranch(name)
  }

  private static func number(_ name: String) -> String? {
    guard name.hasPrefix("#") else { return nil }
    let digits = name.dropFirst()
    return digits.allSatisfy { ("0"..."9").contains($0) } ? String(digits) : nil
  }

  private static func isExcludedByLetters(_ name: String) -> Bool {
    name.contains(where: \.isWhitespace) || !name.allSatisfy(\.isASCII) || name.hasPrefix("-")
  }
}
