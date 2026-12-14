import AppKit

/// 行の中身（字組みした文字とボタン）を組む。中身の同一性（`key`）が変わったときだけ呼ぶ。
extension ScmRowView {
  static func key(_ item: ScmLayout.Item, _ language: Language) -> String {
    switch item {
    case .allChanges(let count): "a\(count)\(language)"
    case .header(let section, let count, let bulk):
      "h\(section)\(count)\(bulk.canUnstageAll)\(bulk.canStageAll)\(bulk.canDiscardAll)\(language)"
    case .file(let section, let file):
      "f\(section)\(file.path)\u{0}\(file.badge)\(file.canStage)\(file.canDiscard)\(language)"
    case .note(let section, let note): "n\(section)\(note)\(language)"
    }
  }

  /// VoiceOver に渡す中身の文字列。
  static func label(_ item: ScmLayout.Item, _ language: Language) -> String {
    switch item {
    case .allChanges(let count): "\(L10n.string(.editorScmAllChanges, language)), \(count)"
    case .header(let section, let count, _): "\(title(section, language)), \(count)"
    case .file(_, let file): file.path
    case .note(_, let note): noteText(note, language)
    }
  }

  static func content(_ item: ScmLayout.Item, _ language: Language, _ emoji: NSFont?) -> Content {
    switch item {
    case .allChanges(let count):
      .allChanges(
        AllChanges(
          label: TextLine(
            L10n.string(.editorScmAllChanges, language), Theme.Typography.editorScmFile),
          count: TextLine(count.formatted(), Theme.Typography.editorScmCount)))
    case .header(let section, let count, let bulk):
      .header(header(section, count: count, bulk: bulk, language))
    case .file(let section, let file): .file(self.file(section, file, language, emoji))
    case .note(_, let note):
      .note(TextLine(noteText(note, language), Theme.Typography.editorScmNote))
    }
  }

  static func title(_ section: ScmSection, _ language: Language) -> String {
    switch section {
    case .staged: L10n.string(.editorScmStaged, language)
    case .changes: L10n.string(.editorScmChanges, language)
    }
  }

  private static func noteText(_ note: ScmLayout.Note, _ language: Language) -> String {
    switch note {
    case .empty: L10n.string(.editorScmNone, language)
    case .noMatches: L10n.string(.editorFilterNoMatches, language)
    }
  }

  /// 区分の見出し: 「ステージ済み」はすべて解除、「変更」はすべて破棄・すべてステージ。入るファイルが無い一括操作は押せない
  /// 姿で置く。
  private static func header(
    _ section: ScmSection, count: Int, bulk: ScmLayout.Bulk, _ language: Language
  ) -> Header {
    let button = { (control: ScmControl, glyph: RowGlyphShape, enabled: Bool, help: L10nKey) in
      Button(control: control, glyph: glyph, isEnabled: enabled, help: L10n.string(help, language))
    }
    let buttons: [Button] =
      switch section {
      case .staged: [button(.unstageAll, .minus, bulk.canUnstageAll, .editorScmUnstageAll)]
      case .changes:
        [
          button(.discardAll, .discard, bulk.canDiscardAll, .editorScmDiscardAll),
          button(.stageAll, .plus, bulk.canStageAll, .editorScmStageAll),
        ]
      }
    return Header(
      section: section,
      label: TextLine(title(section, language), Theme.Typography.editorScmSection),
      count: TextLine(count.formatted(), Theme.Typography.editorScmCount),
      buttons: buttons)
  }

  /// ファイルの行: ステージ済みは解除、変更は破棄（ホバーか選択のときだけ見せる）・ステージ。git が何も変えない破棄と
  /// ステージは押せない姿で置く（ボタンの位置は行どうしで揃う）。
  private static func file(
    _ section: ScmSection, _ file: ScmChanges.File, _ language: Language, _ emoji: NSFont?
  ) -> File {
    let button = { (control: ScmControl, glyph: RowGlyphShape, enabled: Bool, help: L10nKey) in
      Button(control: control, glyph: glyph, isEnabled: enabled, help: L10n.string(help, language))
    }
    var discard = button(.discard, .discard, file.canDiscard, .editorScmDiscard)
    discard.hoverOnly = true
    let buttons =
      section == .staged
      ? [button(.unstage, .minus, true, .editorScmUnstage)]
      : [discard, button(.stage, .plus, file.canStage, .editorScmStage)]
    let name = (file.path as NSString).lastPathComponent
    return File(
      icon: FileIcons.adaptiveImage(forFile: name),
      name: TextLine(name, Theme.Typography.editorScmFile, glyphs: .chrome(emoji: emoji)),
      directory: TextLine(
        (file.path as NSString).deletingLastPathComponent, Theme.Typography.editorScmPath,
        glyphs: .chrome(emoji: emoji)),
      badge: TextLine(file.badge.label, Theme.Typography.editorScmBadge), badgeKind: file.badge,
      buttons: buttons)
  }
}

extension GitStatus.Divergence {
  /// `↑N ↓M`（0 の側は出さない）。
  var arrows: String {
    [ahead > 0 ? "↑\(ahead)" : nil, behind > 0 ? "↓\(behind)" : nil].compactMap { $0 }
      .joined(separator: " ")
  }
}
