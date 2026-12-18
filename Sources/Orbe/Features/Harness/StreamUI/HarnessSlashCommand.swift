import Foundation

/// `/` スラッシュ補完ポップアップの 1 候補。
struct HarnessSlashCandidate: Identifiable, Equatable, Sendable {
  enum Kind: Equatable, Sendable {
    case command
    case skill(source: HarnessRoleSource, overridesUser: Bool)
  }

  let name: String
  let description: String
  let kind: Kind

  var id: String { name }
}

/// 入力欄の `/model` 指示。
enum HarnessSlashModelCommand: Equatable {
  /// 引数なし（モデルポップオーバーを開く）。
  case openPalette
  /// 引数付き（モデル ID を直接指定する）。
  case setModel(String)
}

/// 入力欄の `/` 指示の解釈（`HarnessHub` の送信時解釈と同じ空白基準）。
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
