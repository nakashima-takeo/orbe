import Foundation

enum WorktreePaletteFirstInput {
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
