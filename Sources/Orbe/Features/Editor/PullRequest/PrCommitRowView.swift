import AppKit

/// PR のパネルのコミットの列の 1 行（コミット・欠けの行）を描く。押せない（地も付けない）。字は中身が変わったときだけ組み直す。
final class PrCommitRowView: ListRowView {
  private enum Content {
    case note(TextLine)
    case commit(title: TextLine, meta: TextLine, isFirst: Bool)
  }

  private struct Key: Equatable {
    let item: PrCommitLayout.Item
    let meta: String
    let language: Language
    let emoji: String?
  }

  private var content: Content?
  private var key: Key?

  /// 最初の行を描く前に 1 度だけ要る準備（色の解決・字体の初回の字組み）。
  static func prepare(for appearance: NSAppearance) {
    _ = RowColors.of(appearance)
    _ = PrRowColors.of(appearance)
    TextLine.prepare([
      Theme.Typography.editorPrCommitTitle, Theme.Typography.editorPrCommitMeta,
      Theme.Typography.editorScmDirectory,
    ])
  }

  /// 行 `item` を時刻 `now` で見せる。中身（相対の時刻の文を含む）が変わったときだけ字を組み直す。
  func show(_ item: PrCommitLayout.Item, language: Language, emoji: NSFont?, now: Date) {
    let meta: String
    switch item {
    case .olderCommits(let hidden):
      meta = L10n.format(.editorPrOlderCommitsHidden, language, hidden)
    case .commit(let commit, _): meta = Self.meta(commit, language: language, now: now)
    }
    let key = Key(item: item, meta: meta, language: language, emoji: emoji?.fontName)
    guard key != self.key else { return }
    self.key = key
    switch item {
    case .olderCommits:
      content = .note(TextLine(meta, Theme.Typography.editorScmDirectory))
      setAccessibilityLabel(meta)
    case .commit(let commit, let isFirst):
      content = .commit(
        title: TextLine(
          commit.headline, Theme.Typography.editorPrCommitTitle, glyphs: .chrome(emoji: emoji)),
        meta: TextLine(meta, Theme.Typography.editorPrCommitMeta, glyphs: .chrome(emoji: emoji)),
        isFirst: isFirst)
      setAccessibilityLabel("\(commit.headline), \(meta)")
    }
    needsDisplay = true
  }

  /// `短い sha · 作者 · 相対の時刻`（作者と時刻は、読めたものだけ）。
  static func meta(_ commit: GitHubPullRequestContent.Commit, language: Language, now: Date)
    -> String
  {
    var parts = [String(commit.oid.prefix(7))]
    if let author = commit.author { parts.append(author) }
    if let date = commit.authoredAt {
      parts.append(ElapsedText.ago(date, now: now, language: language))
    }
    return parts.joined(separator: " · ")
  }

  override func drawContent(_ colors: RowColors, in context: CGContext) {
    let pr = PrRowColors.of(effectiveAppearance)
    let inset = Theme.Layout.editorPrCommitInset
    switch content {
    case .note(let text):
      let x = inset + 4 + Theme.Layout.editorPrCommitGuide + 4
      text.draw(
        at: x, top: top(text), width: max(0, bounds.width - x - inset), colors.muted, context)
    case .commit(let title, let meta, let isFirst):
      let column = inset + 4
      let guide = Theme.Layout.editorPrCommitGuide
      let lineX = column + (guide - 1) / 2
      let lineTop: CGFloat = isFirst ? 13 : 0
      context.setFillColor(pr.commitLine)
      context.fill(NSRect(x: lineX, y: lineTop, width: 1, height: bounds.height - lineTop))
      let dot = Theme.Layout.editorPrCommitDot
      let ring = NSRect(x: column + (guide - dot) / 2, y: 9, width: dot, height: dot)
      context.setFillColor(pr.commitDotGround)
      context.fillEllipse(in: ring)
      context.setStrokeColor(colors.muted)
      context.setLineWidth(1.5)
      context.strokeEllipse(in: ring.insetBy(dx: 0.75, dy: 0.75))
      let x = column + guide + 4
      let width = max(0, bounds.width - inset - 8 - x)
      title.draw(at: x, top: 5, width: width, colors.secondary, context)
      meta.draw(at: x, top: snap(5 + title.height + 1), width: width, colors.muted, context)
    case nil: break
    }
  }
}
