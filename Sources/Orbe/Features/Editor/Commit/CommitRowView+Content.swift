import AppKit

/// コミット一覧の 1 行の文言・CoreText 行・アクセシビリティラベルの組み立て。
extension CommitRowView {
  static func metaText(
    for item: CommitListLayout.Item, language: Language, now: Date
  ) -> String {
    switch item {
    case .commit(let summary, _, _, _, _):
      return meta(summary, language: language, now: now)
    case .leadingNote, .file, .childNote, .more:
      return ""
    }
  }

  static func accessibilityText(
    _ item: CommitListLayout.Item, meta: String, language: Language
  ) -> String {
    switch item {
    case .leadingNote(let note):
      return leadingNoteString(note, language: language)
    case .commit(let summary, _, _, _, _):
      return "\(summary.subject), \(meta)"
    case .file(_, let file, _):
      return file.path
    case .childNote(_, let kind):
      return noteString(kind, language: language)
    case .more:
      return L10n.string(.editorScmShowMore, language)
    }
  }

  private static func leadingNoteString(
    _ note: CommitListLayout.LeadingNote, language: Language
  ) -> String {
    switch note {
    case .olderCommits(let count):
      L10n.format(.editorPrOlderCommitsHidden, language, count)
    }
  }

  private static func noteString(_ kind: CommitListLayout.ChildNote, language: Language) -> String {
    switch kind {
    case .loading: L10n.string(.commonLoading, language)
    case .empty: L10n.string(.editorCommitEmptyChildNote, language)
    case .failed: L10n.string(.editorCommitUnavailableChildNote, language)
    }
  }

  static func makeContent(
    _ item: CommitListLayout.Item, meta: String, language: Language, emoji: NSFont?
  ) -> Content {
    switch item {
    case .leadingNote(let note):
      return .leadingNote(
        TextLine(leadingNoteString(note, language: language), Theme.Typography.editorCommitRowNote))
    case .commit(let summary, let isFirst, let isLast, let isExpanded, let isActive):
      let titleFont =
        isActive
        ? Theme.Typography.editorCommitRowTitleActive : Theme.Typography.editorCommitRowTitle
      let refs =
        summary.localBranches.map {
          (TextLine($0, Theme.Typography.editorCommitRowRef, glyphs: .chrome(emoji: emoji)), true)
        }
        + summary.remoteBranches.map {
          (TextLine($0, Theme.Typography.editorCommitRowRef, glyphs: .chrome(emoji: emoji)), false)
        }
      return .commit(
        Commit(
          title: TextLine(summary.subject, titleFont, glyphs: .chrome(emoji: emoji)),
          meta: TextLine(meta, Theme.Typography.editorCommitRowMeta, glyphs: .chrome(emoji: emoji)),
          isFirst: isFirst, isLast: isLast, isExpanded: isExpanded, isActive: isActive,
          isUnpushed: summary.isUnpushed, refs: refs))
    case .file(_, let file, let shortDirectory):
      let name = (file.path as NSString).lastPathComponent
      let badge = GitStatus.Badge(file.status)
      return .file(
        File(
          icon: FileIcons.adaptiveImage(forFile: name),
          name: TextLine(name, Theme.Typography.editorCommitRowFile, glyphs: .chrome(emoji: emoji)),
          directory: shortDirectory.isEmpty
            ? nil
            : TextLine(
              shortDirectory, Theme.Typography.editorCommitRowDirectory,
              glyphs: .chrome(emoji: emoji)),
          badge: TextLine(badge.label, Theme.Typography.editorCommitRowBadge),
          badgeKind: badge))
    case .childNote(_, let kind):
      return .note(
        TextLine(noteString(kind, language: language), Theme.Typography.editorCommitRowNote))
    case .more:
      return .more(
        TextLine(L10n.string(.editorScmShowMore, language), Theme.Typography.editorCommitRowMore))
    }
  }
}
