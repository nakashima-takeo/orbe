import AppKit

/// 行の中身（字組みした文字）を組む。中身の同一性（`key`）が変わったときだけ呼ぶ。
extension PrRowView {
  /// 行を描くのに要る、行の組の外の事実——確認済みの数（フォルダは配下、ファイルは 0 か 1）と、ツリーで見せているか、
  /// ファイルのコメントの数。
  struct Facts: Equatable {
    let viewed: Int
    let asTree: Bool
    var comments = 0
  }

  /// 行の中身の同一性——行の組の行・行の組の外の事実・言語・絵文字の字体を、値のまま比べる。
  struct Key: Equatable {
    let item: PrLayout.Item
    let facts: Facts
    let language: Language
    let emoji: String?
  }

  /// VoiceOver に渡す中身の文字列。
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
      // 配下の確認済みが全部なら付いた姿、一部なら横線、無ければ空。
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

  /// ファイルの行（変化の印は `GitStatus.Badge.init(_:)` の PR の規則）。リストならディレクトリも出す。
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
