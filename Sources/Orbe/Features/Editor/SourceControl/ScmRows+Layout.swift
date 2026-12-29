import Foundation
import OrbeEditorCore

struct ScmBranch: Equatable {
  let label: String

  init?(_ branch: GitStatus.Branch?) {
    guard let branch else { return nil }
    if let name = branch.name {
      label = name
    } else if let commit = branch.commit {
      label = String(commit.prefix(7))
    } else {
      return nil
    }
  }
}

struct ScmLayout {
  struct Bulk: Equatable {
    let canUnstageAll: Bool
    let canStageAll: Bool
    let canDiscardAll: Bool

    init(_ changes: ScmChanges) {
      canUnstageAll = !changes.staged.isEmpty
      canStageAll = !changes.committable.isEmpty
      canDiscardAll = !changes.discardable.isEmpty
    }

    init(canUnstageAll: Bool, canStageAll: Bool, canDiscardAll: Bool) {
      self.canUnstageAll = canUnstageAll
      self.canStageAll = canStageAll
      self.canDiscardAll = canDiscardAll
    }
  }

  enum Note: Equatable {
    case empty
    case noMatches
  }

  enum Item: Equatable {
    case allChanges(count: Int)
    case header(ScmSection, count: Int, bulk: Bulk)
    case file(ScmSection, ScmChanges.File)
    case note(ScmSection, Note)
  }

  let items: [Item]
  let index: [ScmRowID: Int]
  let fileRanges: [ScmSection: Range<Int>]
  let metrics: RowListMetrics

  static let empty = ScmLayout(items: [], index: [:], fileRanges: [:])

  init(items: [Item], index: [ScmRowID: Int], fileRanges: [ScmSection: Range<Int>]) {
    self.items = items
    self.index = index
    self.fileRanges = fileRanges
    metrics = RowListMetrics(
      heights: items.map(Self.height), fallback: Theme.Layout.editorRow)
  }

  static func height(of item: Item) -> CGFloat {
    switch item {
    case .allChanges:
      Theme.Layout.editorRow + Theme.Layout.editorScmAllGap
    case .header(let section, _, _):
      Theme.Layout.editorScmSectionHead + Theme.Layout.editorScmSectionGap
        + (section == .changes ? Theme.Layout.editorScmSectionSpace : 0)
    case .file: Theme.Layout.editorRow
    case .note: Theme.Layout.editorScmNote
    }
  }

  static func build(_ changes: ScmChanges, filter: String) -> ScmLayout {
    var items: [Item] = []
    var index: [ScmRowID: Int] = [:]
    var ranges: [ScmSection: Range<Int>] = [:]
    items.reserveCapacity(changes.staged.count + changes.changes.count + 5)
    index[.allChanges] = 0
    items.append(.allChanges(count: changes.count))
    let bulk = Bulk(changes)
    for section in ScmSection.allCases {
      let files = changes.files(in: section)
      index[.section(section)] = items.count
      items.append(.header(section, count: files.count, bulk: bulk))
      let start = items.count
      for file in files where filter.isEmpty || file.path.localizedCaseInsensitiveContains(filter) {
        index[.file(section, file.path)] = items.count
        items.append(.file(section, file))
      }
      ranges[section] = start..<items.count
      if items.count == start { items.append(.note(section, files.isEmpty ? .empty : .noMatches)) }
    }
    return ScmLayout(items: items, index: index, fileRanges: ranges)
  }

  func fileID(in section: ScmSection, at offset: Int, skipping skipped: Int? = nil) -> ScmRowID? {
    guard let range = fileRanges[section] else { return nil }
    let skips = skipped.map(range.contains) ?? false
    let count = range.count - (skips ? 1 : 0)
    guard count > 0 else { return nil }
    var row = range.lowerBound + min(max(0, offset), count - 1)
    if skips, let skipped, row >= skipped { row += 1 }
    return id(at: row)
  }

  func anchor(pressing row: Int, in section: ScmSection) -> RowListAnchor<ScmRowID>? {
    guard let pressed = id(at: row), let range = fileRanges[section] else { return nil }
    return RowListAnchor(
      pressed: pressed,
      successor: fileID(in: section, at: row - range.lowerBound, skipping: row))
  }

  func id(at row: Int) -> ScmRowID? {
    guard row >= 0, row < items.count else { return nil }
    switch items[row] {
    case .allChanges: return .allChanges
    case .header(let section, _, _): return .section(section)
    case .file(let section, let file): return .file(section, file.path)
    case .note: return nil
    }
  }
}
