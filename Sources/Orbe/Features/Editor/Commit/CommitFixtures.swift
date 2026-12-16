#if DEBUG
  import AppKit

  extension EditorPaneView {
    /// 本体に出しているコミット一覧が撮影できる姿に揃った（gallery / flow の待ち合わせ）——詳細が確定し、左列の行に読み込み中が
    /// 残らず、一覧のファイル列が詳細と揃って組み立て待ちが無く、見えている区画の差分を描き終え、先頭の概要の本文を組み終えた。
    /// 本体がコミット一覧でなければ偽。
    var isShownCommitListSettled: Bool {
      guard let list = diffList, case .commit(let oid, let origin)? = shownDiffList,
        let entry = commitDetails.entries[oid], entry != .loading, !list.preparingScheduled
      else { return false }
      if case .loaded(let detail) = entry, list.files.count != detail.files.count { return false }
      let tree = origin == .changes ? scm.commitTree : pullRequest.commitTree
      guard !tree.layout.items.contains(.childNote(oid: oid, kind: .loading)) else { return false }
      let keys = list.stack.visibleSections.compactMap { $0.base as? EditorDiff.Key }
        .filter { !list.isCollapsed($0) }
      let drawn = keys.allSatisfy { key in
        guard let diff = list.diff(of: key) else { return false }
        if case .unavailable = diff.content { return true }
        return diff.isCaughtUp
      }
      return drawn && (list.lead as? CommitOverviewZone)?.isBodySettled ?? true
    }
  }
#endif
