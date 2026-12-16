import AppKit

/// コミット一覧の選択可能な行の同一性（行の番号がずれても同じ行を指す）。
enum CommitRowID: Hashable {
  case commit(oid: String)
  case file(oid: String, path: String)
}

/// コミット一覧の行の組——先頭注記・コミット行・展開中の子ファイル行・子注記行・「さらに表示」と、選択索引・行高配列。
struct CommitListLayout: Equatable {
  enum LeadingNote: Equatable {
    case olderCommits(Int)
  }

  enum ChildNote: Equatable {
    case loading
    case empty
    case failed
  }

  enum Item: Equatable {
    case leadingNote(LeadingNote)
    case commit(CommitSummary, isFirst: Bool, isLast: Bool, isExpanded: Bool, isActive: Bool)
    case file(oid: String, file: GitCommitDetail.File, shortDirectory: String)
    case childNote(oid: String, kind: ChildNote)
    case more
  }

  let items: [Item]
  let index: [CommitRowID: Int]
  let heights: [CGFloat]

  static let empty = CommitListLayout(items: [], index: [:], heights: [])

  static func height(of item: Item) -> CGFloat {
    switch item {
    case .commit(let summary, _, _, _, _):
      let hasRefs = !summary.localBranches.isEmpty || !summary.remoteBranches.isEmpty
      return hasRefs
        ? Theme.Layout.editorCommitRowWithRefsHeight
        : Theme.Layout.editorCommitRowHeight
    case .file, .childNote:
      return Theme.Layout.editorCommitChildRow
    case .leadingNote, .more:
      return Theme.Layout.editorCommitMoreRow
    }
  }

  static func build(
    commits: [CommitSummary], leadingNote: LeadingNote? = nil, hasMore: Bool,
    expanded: Set<String>, details: [String: CommitDetailStore.Entry], activeOid: String?
  ) -> CommitListLayout {
    var items: [Item] = []
    var index: [CommitRowID: Int] = [:]
    var heights: [CGFloat] = []
    let capacity = commits.count + (leadingNote != nil ? 1 : 0) + (hasMore ? 1 : 0)
    items.reserveCapacity(capacity)
    heights.reserveCapacity(capacity)

    if let leadingNote {
      let item = Item.leadingNote(leadingNote)
      items.append(item)
      heights.append(height(of: item))
    }

    for (offset, commit) in commits.enumerated() {
      let isFirst = offset == 0 && leadingNote == nil
      let isLast = offset == commits.count - 1 && !hasMore
      let isExpanded = expanded.contains(commit.oid)
      let isActive = commit.oid == activeOid
      let item = Item.commit(
        commit, isFirst: isFirst, isLast: isLast, isExpanded: isExpanded, isActive: isActive)
      index[.commit(oid: commit.oid)] = items.count
      items.append(item)
      heights.append(height(of: item))

      guard isExpanded else { continue }
      appendChildren(
        of: commit.oid, entry: details[commit.oid], items: &items, index: &index, heights: &heights)
    }

    if hasMore {
      items.append(.more)
      heights.append(height(of: .more))
    }
    return CommitListLayout(items: items, index: index, heights: heights)
  }

  private static func appendChildren(
    of oid: String, entry: CommitDetailStore.Entry?,
    items: inout [Item], index: inout [CommitRowID: Int], heights: inout [CGFloat]
  ) {
    switch entry {
    case .loaded(let detail) where !detail.files.isEmpty:
      for file in detail.files {
        let directory = (file.path as NSString).deletingLastPathComponent
        let child = Item.file(oid: oid, file: file, shortDirectory: directory)
        index[.file(oid: oid, path: file.path)] = items.count
        items.append(child)
        heights.append(height(of: child))
      }
    case .loaded:
      let note = Item.childNote(oid: oid, kind: .empty)
      items.append(note)
      heights.append(height(of: note))
    case .failed:
      let note = Item.childNote(oid: oid, kind: .failed)
      items.append(note)
      heights.append(height(of: note))
    case .loading, nil:
      let note = Item.childNote(oid: oid, kind: .loading)
      items.append(note)
      heights.append(height(of: note))
    }
  }

  /// 行 `row` の選択 ID（範囲外・先頭注記・子注記・「さらに表示」は nil）。
  func id(at row: Int) -> CommitRowID? {
    guard items.indices.contains(row) else { return nil }
    switch items[row] {
    case .commit(let summary, _, _, _, _): return .commit(oid: summary.oid)
    case .file(let oid, let file, _): return .file(oid: oid, path: file.path)
    case .leadingNote, .childNote, .more: return nil
    }
  }
}
