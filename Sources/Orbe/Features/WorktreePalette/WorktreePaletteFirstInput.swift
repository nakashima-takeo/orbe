import Foundation

/// パレットから Issue・PR で始める agent への最初の入力（Orbe が UI の言語で組む）。番号と URL だけを載せ、本文も
/// タイトルも載せない——どちらも第三者が書ける文面で、利用者の発言として扱われる位置（最初の入力）に置くと、
/// そこに書かれた指示を agent が利用者の指示として実行する。中身は agent に gh で読ませ、ツールの結果として扱わせる。
/// 引数の位置とクォートは `AgentCatalog.startCommand(firstInput:)` が持つ。
enum WorktreePaletteFirstInput {
  /// 入力の元。ID と種別だけを持ち、第三者が書ける文字列を受け取らない。
  struct Subject: Equatable {
    let item: GitHubItemID
    let kind: GitHubItemKind
  }

  static func text(for subject: Subject, l10n: LocalizationStore) -> String {
    l10n.format(
      subject.kind == .issue
        ? .worktreePaletteFirstInputIssue : .worktreePaletteFirstInputPullRequest,
      "\(subject.item.number)", subject.item.url(kind: subject.kind).absoluteString)
  }
}
