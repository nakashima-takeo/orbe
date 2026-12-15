import AppKit

/// コミット一覧の 1 行（コミット行・子ファイル行・子注記行・「さらに表示」）を描く。
/// 縦線は点の所で切り、不透明塗りを重ねない（半透明の左列地や選択地の上でも浮かない）。
final class CommitRowView: ListRowView {
  enum Content {
    case commit(Commit)
    case file(File)
    case note(TextLine)
    case more(TextLine)
  }

  struct Commit {
    let title: TextLine
    let meta: TextLine
    let isFirst: Bool
    let isLast: Bool
    let isExpanded: Bool
    let isActive: Bool
    let isUnpushed: Bool
    let refs: [(label: TextLine, isLocal: Bool)]
  }

  struct File {
    let icon: NSImage?
    let name: TextLine
    let directory: TextLine?
    let badge: TextLine
    let badgeKind: GitStatus.Badge
  }

  private struct GuideGeometry {
    let column: CGFloat
    let lineX: CGFloat
    let textX: CGFloat
  }

  private struct RefSpan {
    let startX: CGFloat
    let top: CGFloat
    let right: CGFloat
  }

  private struct Key: Equatable {
    let item: CommitListLayout.Item
    let meta: String
    let language: Language
    let emoji: String?
  }

  private var content: Content?
  private var key: Key?

  /// 最初の行を描く前に 1 度だけ要る準備（色の解決・字体の初回の字組み・アイコンの準備）。
  static func prepare(for appearance: NSAppearance) {
    FileIcons.prepare(for: appearance)
    _ = RowColors.of(appearance)
    _ = ScmRowColors.of(appearance)
    _ = CommitRowColors.of(appearance)
    TextLine.prepare([
      Theme.Typography.editorCommitRowTitle, Theme.Typography.editorCommitRowTitleActive,
      Theme.Typography.editorCommitRowMeta, Theme.Typography.editorCommitRowRef,
      Theme.Typography.editorCommitRowFile, Theme.Typography.editorCommitRowDirectory,
      Theme.Typography.editorCommitRowBadge, Theme.Typography.editorCommitRowNote,
      Theme.Typography.editorCommitRowMore,
    ])
  }

  /// 行 `item` を時刻 `now` で見せる。中身（相対時刻の文を含む）が変わったときだけ字を組み直す。
  func show(_ item: CommitListLayout.Item, language: Language, emoji: NSFont?, now: Date) {
    let meta = Self.metaText(for: item, language: language, now: now)
    let nextKey = Key(item: item, meta: meta, language: language, emoji: emoji?.fontName)
    guard nextKey != key else { return }
    key = nextKey
    content = Self.makeContent(item, meta: meta, language: language, emoji: emoji)
    setAccessibilityLabel(Self.accessibilityText(item, meta: meta, language: language))
    needsDisplay = true
  }

  /// `<shortSha> · <author> · <相対時刻> [· merge]`（作者と時刻は在るものだけ）。
  static func meta(_ summary: CommitSummary, language: Language, now: Date) -> String {
    var parts = [summary.shortSha]
    if let author = summary.author { parts.append(author) }
    if let date = summary.authoredAt {
      parts.append(ElapsedText.ago(date, now: now, language: language))
    }
    if summary.isMerge { parts.append(L10n.string(.editorCommitMergeTag, language)) }
    return parts.joined(separator: " · ")
  }

  // MARK: - 寸法とホバー

  var band: NSRect {
    let inset = Theme.Layout.editorCommitListInset
    return NSRect(
      x: inset, y: 0, width: max(0, bounds.width - inset * 2), height: bounds.height)
  }

  private var isHovered: Bool {
    pointer.map(band.contains) ?? false
  }

  override func pointerDidChange(from old: NSPoint?) {
    guard content.map(Self.hovers) == true else { return }
    let band = self.band
    let wasIn = old.map(band.contains) ?? false
    let isIn = pointer.map(band.contains) ?? false
    if wasIn != isIn { needsDisplay = true }
  }

  private static func hovers(_ content: Content) -> Bool {
    if case .note = content { return false }
    return true
  }

  // MARK: - 描画

  override func drawSelection(_ color: CGColor, in context: CGContext) {
    fill(band, radius: Theme.Layout.editorTreeRowRadius, color, in: context)
  }

  override func drawContent(_ colors: RowColors, in context: CGContext) {
    let palette = CommitRowColors.of(effectiveAppearance)
    let band = self.band
    if isHovered, !isSelected, let content, Self.hovers(content) {
      if case .more = content {
      } else {
        fill(band, radius: Theme.Layout.editorTreeRowRadius, palette.rowHover, in: context)
      }
    }
    switch content {
    case .commit(let commit): draw(commit, band: band, colors, palette, in: context)
    case .file(let file): draw(file, band: band, colors, palette, in: context)
    case .note(let text): drawNote(text, band: band, colors, palette, in: context)
    case .more(let text): drawMore(text, band: band, colors, in: context)
    case nil: break
    }
  }

  private func guideGeometry(in band: NSRect) -> GuideGeometry {
    let column = band.minX + Theme.Layout.editorCommitColumnPad
    let guide = Theme.Layout.editorCommitGuide
    let lineX = column + (guide - Theme.Stroke.hairline) / 2
    let textX = column + guide + Theme.Layout.editorCommitColumnPad
    return GuideGeometry(column: column, lineX: lineX, textX: textX)
  }

  private func draw(
    _ commit: Commit, band: NSRect, _ colors: RowColors, _ palette: CommitRowColors,
    in context: CGContext
  ) {
    let geo = guideGeometry(in: band)
    let dot = Theme.Layout.editorCommitDot
    let ring = NSRect(
      x: geo.column + (Theme.Layout.editorCommitGuide - dot) / 2,
      y: Theme.Layout.editorCommitDotTop, width: dot, height: dot)

    context.setFillColor(palette.line)
    if !commit.isFirst {
      context.fill(NSRect(x: geo.lineX, y: 0, width: Theme.Stroke.hairline, height: ring.minY))
    }
    if !commit.isLast || commit.isExpanded {
      context.fill(
        NSRect(
          x: geo.lineX, y: ring.maxY, width: Theme.Stroke.hairline,
          height: max(0, bounds.height - ring.maxY)))
    }

    if commit.isUnpushed {
      context.setFillColor(palette.accent)
      context.fillEllipse(in: ring)
    } else {
      let stroke = Theme.Layout.editorCommitDotStroke
      context.setStrokeColor(colors.muted)
      context.setLineWidth(stroke)
      context.strokeEllipse(in: ring.insetBy(dx: stroke / 2, dy: stroke / 2))
    }

    let right = band.maxX - Theme.Layout.editorCommitTrailingPad
    let width = max(0, right - geo.textX)
    let titleTop = Theme.Layout.editorCommitTitleTop
    let titleColor = commit.isActive || isSelected ? colors.primary : colors.secondary
    commit.title.draw(at: geo.textX, top: titleTop, width: width, titleColor, context)

    let metaTop = snap(titleTop + commit.title.height + Theme.Layout.editorCommitMetaGap)
    commit.meta.draw(at: geo.textX, top: metaTop, width: width, colors.muted, context)

    if !commit.refs.isEmpty {
      let refTop = snap(metaTop + commit.meta.height + Theme.Layout.editorCommitRefTop)
      drawRefs(
        commit.refs, in: RefSpan(startX: geo.textX, top: refTop, right: right),
        colors: colors, palette: palette, in: context)
    }
  }

  private func drawRefs(
    _ refs: [(label: TextLine, isLocal: Bool)], in span: RefSpan,
    colors: RowColors, palette: CommitRowColors, in context: CGContext
  ) {
    let height = Theme.Layout.editorCommitRefHeight
    let padX = Theme.Layout.editorCommitRefPadX
    let glyph = Theme.Layout.editorCommitRefGlyph
    let glyphGap = Theme.Layout.editorCommitRefGlyphGap
    let refGap = Theme.Layout.editorCommitRefGap
    let chrome = padX * 2 + glyph + glyphGap
    var x = span.startX

    for (index, ref) in refs.enumerated() {
      let fullWidth = chrome + snap(ref.label.width, .up)
      let available = span.right - x
      let width: CGFloat
      if index == 0 {
        guard available > chrome else { break }
        width = min(fullWidth, available)
      } else {
        guard fullWidth <= available else { break }
        width = fullWidth
      }
      let rect = NSRect(x: x, y: span.top, width: width, height: height)
      fill(
        rect, radius: Theme.Layout.editorCommitRefRadius,
        ref.isLocal ? palette.localRefGround : palette.remoteRefGround, in: context)
      let ink = ref.isLocal ? palette.accent : colors.secondary
      RowGlyphShape.branch.draw(
        in: NSRect(x: x + padX, y: rect.midY - glyph / 2, width: glyph, height: glyph), ink,
        in: context)
      ref.label.draw(
        at: x + padX + glyph + glyphGap, top: snap(rect.midY - ref.label.height / 2),
        width: max(0, width - chrome), ink, context)
      x += width + refGap
      if width < fullWidth { break }
    }
  }

  private func draw(
    _ file: File, band: NSRect, _ colors: RowColors, _ palette: CommitRowColors,
    in context: CGContext
  ) {
    let geo = guideGeometry(in: band)
    context.setFillColor(palette.line)
    context.fill(NSRect(x: geo.lineX, y: 0, width: Theme.Stroke.hairline, height: bounds.height))

    let gap = Theme.Layout.editorCommitFileGap
    var x = geo.textX
    drawIcon(file.icon, at: x)
    x += Theme.Layout.editorFileIcon + gap

    let badgeColumn =
      band.maxX - Theme.Layout.editorCommitTrailingPad - Theme.Layout.editorCommitFileBadge
    let scm = ScmRowColors.of(effectiveAppearance)
    file.badge.draw(
      at: snap(badgeColumn + (Theme.Layout.editorCommitFileBadge - file.badge.width) / 2),
      top: top(file.badge), scm.badge(file.badgeKind), context)

    let limit = badgeColumn - gap
    let nameWidth = min(snap(file.name.width, .up), max(0, limit - x))
    file.name.draw(
      at: x, top: top(file.name), width: nameWidth, isSelected ? colors.primary : colors.secondary,
      context)
    x += nameWidth + gap
    if let directory = file.directory, limit > x {
      directory.draw(at: x, top: top(directory), width: limit - x, colors.tertiary, context)
    }
  }

  private func drawNote(
    _ text: TextLine, band: NSRect, _ colors: RowColors, _ palette: CommitRowColors,
    in context: CGContext
  ) {
    let geo = guideGeometry(in: band)
    context.setFillColor(palette.line)
    context.fill(NSRect(x: geo.lineX, y: 0, width: Theme.Stroke.hairline, height: bounds.height))
    let x = geo.column + Theme.Layout.editorCommitGuide + Theme.Layout.editorCommitNoteLeadingOffset
    let right = band.maxX - Theme.Layout.editorCommitTrailingPad
    text.draw(at: x, top: top(text), width: max(0, right - x), colors.muted, context)
  }

  private func drawMore(
    _ text: TextLine, band: NSRect, _ colors: RowColors, in context: CGContext
  ) {
    let geo = guideGeometry(in: band)
    let right = band.maxX - Theme.Layout.editorCommitTrailingPad
    text.draw(
      at: geo.textX, top: top(text), width: max(0, right - geo.textX),
      isHovered ? colors.primary : colors.muted, context)
  }
}

extension CommitRowView {
  fileprivate static func metaText(
    for item: CommitListLayout.Item, language: Language, now: Date
  ) -> String {
    switch item {
    case .commit(let summary, _, _, _, _):
      return meta(summary, language: language, now: now)
    case .file, .childNote, .more:
      return ""
    }
  }

  fileprivate static func accessibilityText(
    _ item: CommitListLayout.Item, meta: String, language: Language
  ) -> String {
    switch item {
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

  fileprivate static func noteString(_ kind: CommitListLayout.ChildNote, language: Language)
    -> String
  {
    switch kind {
    case .loading: L10n.string(.commonLoading, language)
    case .empty: L10n.string(.editorCommitEmptyChildNote, language)
    case .failed: L10n.string(.editorCommitUnavailableChildNote, language)
    }
  }

  fileprivate static func makeContent(
    _ item: CommitListLayout.Item, meta: String, language: Language, emoji: NSFont?
  ) -> Content {
    switch item {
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

/// コミット一覧の行が使う色（外観ごとに 1 度だけ解決して使い回す）。
private struct CommitRowColors {
  let line: CGColor
  let rowHover: CGColor
  let accent: CGColor
  let localRefGround: CGColor
  let remoteRefGround: CGColor

  @MainActor private static let resolved = PerAppearance { CommitRowColors() }

  @MainActor static func of(_ appearance: NSAppearance) -> CommitRowColors { resolved(appearance) }

  private init() {
    line = EditorStyle.hairline(Theme.Opacity.editorCommitLine).cgColor
    rowHover = EditorStyle.fill(Theme.Opacity.editorCommitRowHover).cgColor
    accent = Theme.Color.accentBright.cgColor
    localRefGround =
      Theme.Color.accentPrimary.withAlphaComponent(Theme.Opacity.editorCommitLocalRefGround).cgColor
    remoteRefGround =
      Theme.Color.surfaceInk.withAlphaComponent(Theme.Opacity.editorCommitRemoteRefGround).cgColor
  }
}
