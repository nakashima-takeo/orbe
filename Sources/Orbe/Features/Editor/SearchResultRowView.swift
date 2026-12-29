import AppKit
import OrbeEditorCore

final class SearchResultRowView: ListRowView {

  private enum Key: Equatable {
    case file(ProjectSearch.RowID, count: Int, isCollapsed: Bool)
    case match(ProjectSearch.RowID, SearchPreview)
  }

  private enum Content {
    case file(FileContent)
    case match(MatchContent)
  }

  private struct FileContent {
    let isCollapsed: Bool
    let icon: NSImage?
    let name: TextLine
    let directory: TextLine
    let count: TextLine
  }

  private struct MatchContent {
    let before: TextLine
    let beforeGap: CGFloat
    let match: TextLine
    let after: TextLine
  }

  private var key: Key?
  private var emoji: NSFont?
  private var content: Content?

  private static let hitRadius: CGFloat = 2
  private static let countPadding: CGFloat = 5
  private static let matchEllipsisWidth = TextLine.ellipsisWidth(
    Theme.Typography.editorSearchMatch)

  static func prepare(for appearance: NSAppearance) {
    FileIcons.prepare(for: appearance)
    _ = RowColors.of(appearance)
    _ = SearchRowColors.of(appearance)
    _ = chevron(size: Theme.Layout.editorSearchChevron)
    TextLine.prepare([
      Theme.Typography.editorSearchFile, Theme.Typography.editorSearchDirectory,
      Theme.Typography.editorSearchMatch, Theme.Typography.editorSearchCount,
    ])
  }

  func show(_ row: ProjectSearch.Row, emoji: NSFont?) {
    let key: Key
    switch row {
    case .file(let file, let isCollapsed):
      key = .file(row.id, count: file.count, isCollapsed: isCollapsed)
    case .match(_, _, let match):
      key = .match(row.id, match.preview)
    }
    guard key != self.key || emoji !== self.emoji else { return }
    self.key = key
    self.emoji = emoji
    switch row {
    case .file(let file, let isCollapsed):
      let name = (file.path as NSString).lastPathComponent
      let directory = (file.path as NSString).deletingLastPathComponent
      content = .file(
        FileContent(
          isCollapsed: isCollapsed, icon: FileIcons.adaptiveImage(forFile: name),
          name: TextLine(name, Theme.Typography.editorSearchFile, glyphs: .chrome(emoji: emoji)),
          directory: TextLine(
            directory, Theme.Typography.editorSearchDirectory, glyphs: .chrome(emoji: emoji),
            truncating: .start),
          count: TextLine(file.count.formatted(), Theme.Typography.editorSearchCount)))
      setAccessibilityLabel(
        [name, directory, "\(file.count)"].filter { !$0.isEmpty }.joined(separator: ", "))
    case .match(_, _, let match):
      let font = Theme.Typography.editorSearchMatch
      let preview = match.preview
      let bodyEnd =
        preview.before.lastIndex { $0 != " " }.map { preview.before.index(after: $0) }
        ?? preview.before.startIndex
      let beforeBody = String(preview.before[..<bodyEnd])
      let beforeSpaces = String(preview.before[bodyEnd...])
      content = .match(
        MatchContent(
          before: TextLine(beforeBody, font, truncating: .start),
          beforeGap: TextLine(beforeSpaces, font).width,
          match: TextLine(preview.match, font),
          after: TextLine(preview.after, font)))
      setAccessibilityLabel(preview.before + preview.match + preview.after)
    }
    needsDisplay = true
  }

  override func drawContent(_ colors: RowColors, in context: CGContext) {
    let search = SearchRowColors.of(effectiveAppearance)
    switch content {
    case .file(let file): draw(file, colors, search, in: context)
    case .match(let match): draw(match, colors, search, in: context)
    case nil: break
    }
  }

  private func draw(
    _ file: FileContent, _ colors: RowColors, _ search: SearchRowColors, in context: CGContext
  ) {
    let gap = Theme.Space.note
    var x = Theme.Space.beat
    drawChevron(
      at: x, size: Theme.Layout.editorSearchChevron, open: !file.isCollapsed, colors.muted,
      in: context)
    x += Theme.Layout.editorSearchChevron + gap
    drawIcon(file.icon, at: x)
    x += Theme.Layout.editorFileIcon + gap

    let badgeWidth = max(
      Theme.Layout.editorSearchCountWidth, snap(file.count.width, .up) + Self.countPadding * 2)
    let badgeHeight = max(Theme.Layout.editorSearchCountHeight, snap(file.count.height))
    let badge = NSRect(
      x: bounds.width - Theme.Space.beat - badgeWidth, y: snap((bounds.height - badgeHeight) / 2),
      width: badgeWidth, height: badgeHeight)
    fill(badge, radius: badgeHeight / 2, search.countFill, in: context)
    file.count.draw(
      at: snap(badge.midX - file.count.width / 2), top: snap(badge.midY - file.count.height / 2),
      colors.secondary, context)

    let limit = badge.minX - gap * 2
    let nameWidth = min(snap(file.name.width, .up), max(0, limit - x))
    file.name.draw(
      at: x, top: top(file.name), width: nameWidth, colors.primary, context)
    x += nameWidth + gap
    let directoryWidth = min(snap(file.directory.width, .up), limit - x)
    file.directory.draw(
      at: x, top: top(file.directory), width: directoryWidth,
      colors.tertiary, context)
  }

  private func draw(
    _ match: MatchContent, _ colors: RowColors, _ search: SearchRowColors, in context: CGContext
  ) {
    let ellipsis = Self.matchEllipsisWidth
    let x = Theme.Layout.editorSearchMatchIndent
    let room = max(0, bounds.width - Theme.Space.beat - x)
    let before = snap(match.before.width + match.beforeGap, .up)
    let after = snap(match.after.width, .up)
    let afterMin = min(after, ellipsis)
    let matchWidth = min(
      snap(match.match.width, .up), max(0, room - min(before, ellipsis) - afterMin))
    let beforeWidth = min(before, max(0, room - matchWidth - afterMin))

    let top = top(match.match)
    var beforeUsed = beforeWidth
    if let body = match.before.fitted(beforeWidth - match.beforeGap) {
      match.before.draw(body, at: x, top: top, colors.tertiary, context)
      beforeUsed = snap(TextLine.width(of: body) + match.beforeGap, .up)
    }
    let afterWidth = min(after, room - beforeUsed - matchWidth)
    let hitLeft = x + beforeUsed
    let hitRight = hitLeft + matchWidth
    let hit = NSRect(
      x: hitLeft, y: top, width: hitRight - hitLeft, height: snap(match.match.height))
    fill(hit, radius: Self.hitRadius, search.hit, in: context)
    match.match.draw(
      at: hitLeft, top: top, width: matchWidth, colors.primary, context)
    match.after.draw(
      at: hitRight, top: top, width: afterWidth, colors.muted, context)
  }
}
