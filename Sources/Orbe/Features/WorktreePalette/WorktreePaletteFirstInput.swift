import Foundation

/// パレットから始める agent への最初の入力（Orbe が UI の言語で組む）。Issue・PR は番号と URL だけを載せ、本文も
/// タイトルも載せない——どちらも第三者が書ける文面で、利用者の発言として扱われる位置（最初の入力）に置くと、
/// そこに書かれた指示を agent が利用者の指示として実行する。中身は agent に gh で読ませ、ツールの結果として扱わせる。
/// 引数の位置とクォートは `AgentCatalog.startCommand(firstInput:)` が持つ。
enum WorktreePaletteFirstInput {
  /// 入力の元。Issue・PR は ID と種別だけを持ち、第三者が書ける文字列を受け取らない。
  enum Subject: Equatable {
    case item(GitHubItemID, kind: GitHubItemKind)
    /// 利用者が打った自然文。
    case text(String)
  }

  /// shell と、空の自然文は nil。自然文は前後の空白を落として、そのまま渡す。
  static func text(for subject: Subject, target: WorktreePaletteTarget, l10n: LocalizationStore)
    -> String?
  {
    guard case .agent = target else { return nil }
    switch subject {
    case .item(let item, let kind):
      return l10n.format(
        kind == .issue ? .worktreePaletteFirstInputIssue : .worktreePaletteFirstInputPullRequest,
        "\(item.number)", item.url(kind: kind).absoluteString)
    case .text(let text):
      let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
      return trimmed.isEmpty ? nil : trimmed
    }
  }
}
