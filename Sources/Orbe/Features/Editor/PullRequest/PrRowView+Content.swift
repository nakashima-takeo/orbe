import AppKit

extension PrRowView {
  struct Facts: Equatable {
    let viewed: Int
    let asTree: Bool
    var comments = 0
  }

  struct Key: Equatable {
    let item: PrLayout.Item
    let facts: Facts
    let language: Language
    let emoji: String?
  }

  static func label(_ item: PrLayout.Item, _ facts: Facts, _ language: Language) -> String {
    switch item {
    case .overview: L10n.string(.editorPrOverview, language)
    case .folder(let path, _, _, _, let files):
      "\(path), \(L10n.format(.editorPrViewedCount, language, facts.viewed, files.count))"
    case .file(let path, _, _) where facts.comments > 0:
      "\(path), \(L10n.format(.editorPrCommentCount, language, facts.comments))"
    case .file(let path, _, _): path
    }
  }

  static func content(
    _ item: PrLayout.Item, _ facts: Facts, _ language: Language, _ emoji: NSFont?
  ) -> Content {
    switch item {
    case .overview:
      return .overview(
        TextLine(L10n.string(.editorPrOverview, language), Theme.Typography.editorTreeRow))
    case .folder(_, let names, let depth, let isOpen, let files):
      let check: Check = facts.viewed == files.count ? .on : facts.viewed > 0 ? .partial : .off
      return .folder(
        Folder(
          check: check, depth: depth, isOpen: isOpen,
          icon: FileIcons.adaptiveImage(forFolder: names.last ?? "", isOpen: isOpen),
          prefix: names.count > 1
            ? TextLine(
              names.dropLast().map { $0 + "/" }.joined(), Theme.Typography.editorTreeRow,
              glyphs: .chrome(emoji: emoji), truncating: .start) : nil,
          name: TextLine(
            names.last ?? "", Theme.Typography.editorTreeFolder, glyphs: .chrome(emoji: emoji),
            truncating: .start),
          viewed: L10n.format(.editorPrViewedCount, language, facts.viewed, files.count)))
    case .file(let path, let change, let depth):
      return .file(file(path, change: change, depth: depth, facts, emoji))
    }
  }

  private static func file(
    _ path: String, change: GitHubPullRequestContent.Change, depth: Int, _ facts: Facts,
    _ emoji: NSFont?
  ) -> File {
    let viewed = facts.viewed > 0
    let badge = GitStatus.Badge(change)
    let name = (path as NSString).lastPathComponent
    return File(
      check: viewed ? .on : .off, depth: depth, icon: FileIcons.adaptiveImage(forFile: name),
      name: TextLine(name, Theme.Typography.editorTreeRow, glyphs: .chrome(emoji: emoji)),
      directory: facts.asTree
        ? nil
        : TextLine(
          (path as NSString).deletingLastPathComponent, Theme.Typography.editorScmDirectory,
          glyphs: .chrome(emoji: emoji)),
      badge: TextLine(badge.label, Theme.Typography.editorTreeBadge), badgeKind: badge,
      comments: facts.comments > 0
        ? TextLine(facts.comments.formatted(), Theme.Typography.editorPrCount) : nil,
      isViewed: viewed)
  }
}
