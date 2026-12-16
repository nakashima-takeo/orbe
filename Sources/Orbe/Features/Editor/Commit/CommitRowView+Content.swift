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
    case .file(_, let file):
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
        TextLine(leadingNoteString(note, language: language), Theme.Typography.editorCommitListNote)
      )
    case .commit(let summary, let isFirst, let isLast, let isExpanded, let isActive):
      let titleFont =
        isActive
        ? Theme.Typography.editorCommitListTitleActive : Theme.Typography.editorCommitListTitle
      let refs = makeRefs(
        local: summary.localBranches, remote: summary.remoteBranches, emoji: emoji)
      return .commit(
        Commit(
          title: TextLine(summary.subject, titleFont, glyphs: .chrome(emoji: emoji)),
          meta: TextLine(
            meta, Theme.Typography.editorCommitListMeta, glyphs: .chrome(emoji: emoji)),
          isFirst: isFirst, isLast: isLast, isExpanded: isExpanded, isActive: isActive,
          isUnpushed: summary.isUnpushed, refs: refs))
    case .file(_, let file):
      let name = (file.path as NSString).lastPathComponent
      let directory = (file.path as NSString).deletingLastPathComponent
      let badge = GitStatus.Badge(file.status)
      return .file(
        File(
          icon: FileIcons.adaptiveImage(forFile: name),
          name: TextLine(
            name, Theme.Typography.editorCommitListFile, glyphs: .chrome(emoji: emoji)),
          directory: directory.isEmpty
            ? nil
            : TextLine(
              directory, Theme.Typography.editorCommitListDirectory,
              glyphs: .chrome(emoji: emoji)),
          badge: TextLine(badge.label, Theme.Typography.editorCommitListBadge),
          badgeKind: badge))
    case .childNote(_, let kind):
      return .note(
        TextLine(noteString(kind, language: language), Theme.Typography.editorCommitListNote))
    case .more:
      return .more(
        TextLine(L10n.string(.editorScmShowMore, language), Theme.Typography.editorCommitListMore))
    }
  }

  /// `localBranches` → `remoteBranches` の順に ref 札の `TextLine` を組む。先頭 1 件は必ず保持し、
  /// 2 件目以降はサイドバー最大幅を超えた時点で打ち切って多数の ref による過剰な組版を防ぐ。
  private static func makeRefs(
    local: [String], remote: [String], emoji: NSFont?
  ) -> [(label: TextLine, isLocal: Bool)] {
    guard !local.isEmpty || !remote.isEmpty else { return [] }
    let chrome =
      Theme.Layout.editorCommitListRefPadX * 2
      + Theme.Layout.editorCommitListRefGlyph
      + Theme.Layout.editorCommitListRefGlyphGap
    let refGap = Theme.Layout.editorCommitListRefGap
    let budget = Theme.Layout.editorSidebarMaxWidth
    var refs: [(label: TextLine, isLocal: Bool)] = []
    var used: CGFloat = 0

    func append(_ names: [String], isLocal: Bool) -> Bool {
      for name in names {
        let line = TextLine(
          name, Theme.Typography.editorCommitListRef, glyphs: .chrome(emoji: emoji))
        let pillWidth = chrome + ceil(line.width)
        if !refs.isEmpty, used + pillWidth > budget { return false }
        refs.append((line, isLocal))
        used += pillWidth + refGap
        if used > budget { return false }
      }
      return true
    }

    if append(local, isLocal: true) {
      _ = append(remote, isLocal: false)
    }
    return refs
  }
}
