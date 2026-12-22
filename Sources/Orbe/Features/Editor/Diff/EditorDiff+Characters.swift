import OrbeEditorCore

/// 並列の面の変わった字の範囲——並びと一緒に置き、裏の結果で範囲だけが変われば、並びを置き直さずに範囲だけを面へ渡す。
extension EditorDiff {
  func hunksDidChange(_ change: EditorDocument.HunksChange) {
    switch change {
    case .changed:
      sourcesDidChange()
    case .arrived:
      guard presented != nil, !stale, let document, let surface = newSurface else { return }
      placeCharacters(on: surface)
      if document.hunksAreCurrent, placement != .placed || carried != nil {
        placeFirstView(on: surface)
      }
    }
  }

  /// 今の材料の対から、範囲だけを置き直す。面の並びが今の材料のものでない間（底が替わり、並びの置き直しを待つ間）は、範囲の
  /// 行と並びの行が食い違うので置かない。
  private func placeCharacters(on surface: any TextSurface) {
    guard let applied, applied.mode == .side, let left = oldSurface,
      applied.plan == buildRowPlan()
    else { return }
    let characters = sideCharacters(for: applied.plan)
    surfaces.transact {
      left.setCharacters(characters.left)
      surface.setCharacters(characters.right)
    }
  }

  /// 今の材料から組んだ計画 `plan` の並びの、左右の面の範囲。
  func sideCharacters(for plan: RowPlan) -> DiffRows.SideCharacters {
    switch plan {
    case .twoWay: DiffRows.sideCharacters(twoWayPairs)
    case .layered(let segments, _): DiffRows.layeredSideCharacters(segments, layeredPairs)
    }
  }

  private var twoWayPairs: LinePairs {
    switch resolved {
    case .document: document?.comparison.pairs ?? LinePairs()
    case .revisions(_, let comparison, _, _): comparison.pairs
    case .none, .unavailable, .documentReplacing, .layeredDocument, .layeredRevisions: LinePairs()
    }
  }

  private var layeredPairs: DiffRows.LayeredPairs {
    switch resolved {
    case .layeredDocument(_, let index, let staged, let unstagedReplaces, _):
      var pairs = DiffRows.LayeredPairs(staged: staged.pairs)
      if let document, index != nil, !unstagedReplaces {
        pairs.unstaged = document.comparison.pairs
        pairs.stagedInWorktree = document.carriedToText(staged.pairs)
      }
      return pairs
    case .layeredRevisions(_, let layers):
      return DiffRows.LayeredPairs(
        staged: layers.staged.pairs, unstaged: layers.unstaged.pairs,
        stagedInWorktree: layers.stagedInWorktree)
    case .none, .unavailable, .document, .documentReplacing, .revisions:
      return DiffRows.LayeredPairs()
    }
  }
}
