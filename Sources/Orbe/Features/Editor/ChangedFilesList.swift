import Foundation

struct ScmChangedFilesRows: EditorItemListRows {
  let root: String
  let changes: ScmChanges
  private let allTitle: String
  private let titles: [ScmSection: String]
  private let sections: [(section: ScmSection, parent: Int)]
  let count: Int

  init(
    root: String, changes: ScmChanges, allTitle: String, titles: [ScmSection: String]
  ) {
    self.root = root
    self.changes = changes
    self.allTitle = allTitle
    self.titles = titles
    var sections: [(section: ScmSection, parent: Int)] = []
    var next = changes.all.isEmpty ? 0 : 1
    for section in [ScmSection.staged, .changes] {
      let files = changes.files(in: section).count
      guard files > 0 else { continue }
      sections.append((section, next))
      next += files + 1
    }
    self.sections = sections
    count = next
  }

  func row(at index: Int) -> EditorItemListRow {
    if !changes.all.isEmpty, index == 0 {
      return .parent(title: allTitle, count: changes.count)
    }
    let (section, offset) = locate(index)
    let files = changes.files(in: section)
    guard let offset else { return .parent(title: titles[section] ?? "", count: files.count) }
    let file = files[offset]
    return .file(.changed(file.path, badge: file.badge))
  }

  func id(at index: Int) -> AnyHashable? {
    if !changes.all.isEmpty, index == 0 { return DiffListID.allChanges }
    let (section, offset) = locate(index)
    guard let offset else { return DiffListID.section(section) }
    return EditorDiff.Key(
      root: root, path: changes.files(in: section)[offset].path, kind: section.diffKind)
  }

  func index(of id: AnyHashable) -> Int? {
    if let list = id.base as? DiffListID {
      switch list {
      case .allChanges: return changes.all.isEmpty ? nil : 0
      case .section(let section): return sections.first { $0.section == section }?.parent
      case .pullRequestOverview, .commit: return nil
      }
    }
    guard let key = id.base as? EditorDiff.Key, key.root == root,
      let section = ScmSection(key.kind),
      let parent = sections.first(where: { $0.section == section })?.parent
    else { return nil }
    return changes.index(in: section, path: key.path).map { parent + 1 + $0 }
  }

  private func locate(_ index: Int) -> (ScmSection, Int?) {
    let part = sections.last { $0.parent <= index } ?? sections[0]
    let offset = index - part.parent - 1
    return (part.section, offset < 0 ? nil : offset)
  }
}

struct PrChangedFilesRows: EditorItemListRows {
  let root: String
  let state: PullRequestState
  let order: PrChangedFiles.Order
  let viewed: PullRequestState.ViewedSnapshot
  let overviewTitle: String
  let title: String

  var count: Int { order.files.count + 2 }

  func row(at index: Int) -> EditorItemListRow {
    switch index {
    case 0: return .parent(title: overviewTitle, count: nil, icon: .overview)
    case 1: return .heading(title: title, count: order.files.count, key: nil)
    default:
      let file = order.files[index - 2]
      return .file(
        .changed(
          file.path, badge: GitStatus.Badge(file.change),
          isDimmed: viewed.contains(file.path)))
    }
  }

  func id(at index: Int) -> AnyHashable? {
    switch index {
    case 0: return DiffListID.pullRequestOverview(state)
    case 1: return nil
    default:
      return EditorDiff.Key(
        root: root, path: order.files[index - 2].path, kind: .pullRequest(state))
    }
  }

  func index(of id: AnyHashable) -> Int? {
    if case .pullRequestOverview(let other)? = id.base as? DiffListID {
      return other === state ? 0 : nil
    }
    guard let key = id.base as? EditorDiff.Key, key.root == root,
      key.kind == .pullRequest(state)
    else { return nil }
    return order.index[key.path].map { $0 + 2 }
  }
}

struct CommitChangedFilesRows: EditorItemListRows {
  struct LeadingParent {
    let id: AnyHashable
    let title: String
    let icon: EditorItemListRow.ParentIcon
  }

  let root: String
  let oid: String
  let parent: String?
  let origin: CommitOrigin
  let files: [GitCommitDetail.File]
  let parentTitle: String
  let headingTitle: String
  let leadingParent: LeadingParent?
  private let pathIndex: [String: Int]

  init(
    root: String, oid: String, parent: String?, origin: CommitOrigin,
    files: [GitCommitDetail.File], parentTitle: String, headingTitle: String,
    leadingParent: LeadingParent? = nil
  ) {
    self.root = root
    self.oid = oid
    self.parent = parent
    self.origin = origin
    self.files = files
    self.parentTitle = parentTitle
    self.headingTitle = headingTitle
    self.leadingParent = leadingParent
    var index: [String: Int] = [:]
    index.reserveCapacity(files.count)
    for (offset, file) in files.enumerated() where index[file.path] == nil {
      index[file.path] = offset
    }
    pathIndex = index
  }

  private var commitOffset: Int { leadingParent == nil ? 0 : 1 }

  var count: Int {
    if files.isEmpty { return leadingParent == nil ? 0 : 1 }
    return commitOffset + files.count + 2
  }

  func row(at index: Int) -> EditorItemListRow {
    if let leadingParent, index == 0 {
      return .parent(title: leadingParent.title, count: nil, icon: leadingParent.icon)
    }
    let local = index - commitOffset
    switch local {
    case 0: return .parent(title: parentTitle, count: files.count)
    case 1: return .heading(title: headingTitle, count: files.count, key: nil)
    default:
      let file = files[local - 2]
      return .file(.changed(file.path, badge: GitStatus.Badge(file.status)))
    }
  }

  func id(at index: Int) -> AnyHashable? {
    if let leadingParent, index == 0 { return leadingParent.id }
    let local = index - commitOffset
    switch local {
    case 0: return DiffListID.commit(oid: oid, origin: origin)
    case 1: return nil
    default:
      let file = files[local - 2]
      return EditorDiff.Key(
        root: root, path: file.path,
        kind: .commit(
          EditorDiff.CommitDiff(
            oid: oid, parent: parent, originalPath: file.originalPath, origin: origin)))
    }
  }

  func index(of id: AnyHashable) -> Int? {
    if let leadingParent, id == leadingParent.id { return 0 }
    guard !files.isEmpty else { return nil }
    if case .commit(let otherOid, let otherOrigin)? = id.base as? DiffListID {
      return otherOid == oid && otherOrigin == origin ? commitOffset : nil
    }
    guard let key = id.base as? EditorDiff.Key, key.root == root,
      case .commit(let commit) = key.kind,
      commit.oid == oid, commit.origin == origin
    else { return nil }
    return pathIndex[key.path].map { $0 + commitOffset + 2 }
  }
}

private struct EmptyChangedFilesRows: EditorItemListRows {
  var count: Int { 0 }
  func row(at index: Int) -> EditorItemListRow { preconditionFailure("empty") }
  func id(at index: Int) -> AnyHashable? { nil }
  func index(of id: AnyHashable) -> Int? { nil }
}

extension EditorItemListRow.File {
  static func changed(_ path: String, badge: GitStatus.Badge, isDimmed: Bool = false) -> Self {
    let slash = path.lastIndex(of: "/")
    return Self(
      name: slash.map { String(path[path.index(after: $0)...]) } ?? path, isDimmed: isDimmed,
      directory: slash.map { String(path[..<$0]) } ?? "", badge: badge)
  }
}

@MainActor
final class ChangedFilesList: EditorItemListOwner {
  private unowned let pane: EditorPaneView

  init(pane: EditorPaneView) {
    self.pane = pane
  }

  func itemListContent() -> EditorItemListContent {
    let language = pane.localization.language
    let shown = pane.diff.map { AnyHashable($0.id) } ?? pane.shownDiffList.map { AnyHashable($0) }
    let session = pane.group?.editor
    let screen = session?.screen ?? .changes
    let rows: any EditorItemListRows
    var fallbackSelection: AnyHashable?
    if session?.diffMode(on: screen) == .commits {
      if let commit = shownCommit {
        let detail = pane.commitDetails.detail(oid: commit.oid)
        let files = detail?.files ?? []
        let leadingParent: CommitChangedFilesRows.LeadingParent? =
          if case .pullRequest(let state) = commit.origin {
            CommitChangedFilesRows.LeadingParent(
              id: AnyHashable(DiffListID.pullRequestOverview(state)),
              title: L10n.string(.editorPrBackToOverview, language),
              icon: .overview)
          } else {
            nil
          }
        let root = commit.origin.screen == .pullRequest ? pane.pullRequest.root : pane.scm.root
        rows = CommitChangedFilesRows(
          root: root, oid: commit.oid, parent: detail?.firstParent, origin: commit.origin,
          files: files,
          parentTitle: L10n.format(.editorCommitAllFiles, language, String(commit.oid.prefix(7))),
          headingTitle: L10n.string(.editorCommitChangedFilesHeading, language),
          leadingParent: leadingParent)
        fallbackSelection = leadingParent?.id
      } else {
        rows = EmptyChangedFilesRows()
      }
    } else if screen == .pullRequest,
      let state = pane.pullRequest.state ?? shownPullRequestState
    {
      rows = PrChangedFilesRows(
        root: pane.pullRequest.root, state: state,
        order: state.changedFiles.order(asTree: pane.pullRequest.asTree),
        viewed: state.viewedSnapshot,
        overviewTitle: L10n.string(.editorPrOverviewAllChanges, language),
        title: L10n.string(.editorPrFiles, language))
    } else {
      rows = ScmChangedFilesRows(
        root: pane.scm.root, changes: pane.scm.changes,
        allTitle: L10n.string(.editorScmAllChanges, language),
        titles: [
          .staged: L10n.string(.editorScmStaged, language),
          .changes: L10n.string(.editorScmChanges, language),
        ])
    }
    let selected =
      shown.flatMap { rows.index(of: $0) == nil ? nil : $0 }
      ?? fallbackSelection.flatMap { rows.index(of: $0) == nil ? nil : $0 }
    return EditorItemListContent(
      rows: rows, initialSelection: selected,
      hints: [
        EditorItemListHint(
          key: .glyph(EditorGlyphs.returnKey), label: L10n.string(.editorItemListOpen, language)),
        EditorItemListHint(
          key: .text("esc"), label: L10n.string(.editorItemListClose, language)),
      ])
  }

  private var shownCommit: (oid: String, origin: CommitOrigin)? {
    if case .commit(let commit)? = pane.diff?.id.kind { return (commit.oid, commit.origin) }
    if case .commit(let oid, let origin)? = pane.shownDiffList { return (oid, origin) }
    return nil
  }

  private var shownPullRequestState: PullRequestState? {
    pane.group?.editor.pullRequestState
  }

  func itemListDetail(of id: AnyHashable) -> EditorItemListContent? { nil }

  func itemListCommit(_ id: AnyHashable) -> EditorItemListOutcome {
    if let list = id.base as? DiffListID {
      switch list {
      case .allChanges, .section: pane.openScmList(list, .commit)
      case .pullRequestOverview(let state): pane.openPullRequestOverview(state, .commit)
      case .commit(let oid, let origin):
        pane.openCommitList(oid: oid, origin: origin, opening: .commit, revealsRow: true)
      }
    } else if let key = id.base as? EditorDiff.Key {
      pane.openScmDiff(key, .commit)
    }
    return .close
  }

  func itemListPress(_ id: AnyHashable) {}
}
