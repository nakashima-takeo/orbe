#if DEBUG
  import AppKit

  extension EditorPaneView {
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
