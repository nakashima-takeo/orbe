import OrbeEditorCore

/// 面の変わった字の範囲と、行の中へ差し込む字——並びと一緒に置き、裏の結果で字の位置だけが変われば、並びを置き直さずにそれだけを
/// 面へ渡す（対の組が変われば、並びごと置き直す）。
extension EditorDiff {
  func hunksDidChange(_ change: EditorDocument.HunksChange) {
    switch change {
    case .changed:
      sourcesDidChange()
    case .arrived:
      guard presented != nil, !stale, let document, let surface = newSurface else { return }
      placeComparison(on: surface)
      if document.hunksAreCurrent, placement != .placed || carried != nil {
        placeFirstView(on: surface)
      }
    }
  }

  /// 届いた比べの結果を面へ渡す——計画が、載っている並びと同じなら変わった字だけを、違えば並びを置き直す。材料が揃わず計画を
  /// 組めない間（底が替わり、並びの置き直しを待つ間）は何もしない。
  private func placeComparison(on surface: any TextSurface) {
    guard let applied, let plan = buildRowPlan() else { return }
    guard applied.plan == plan else {
      applyRows()
      return
    }
    switch applied.mode {
    case .inline:
      let made = inlineCharacters(for: plan)
      surfaces.transact {
        surface.setCharacters(made.characters)
        surface.setInsertedCharacters(made.inserted)
      }
    case .side:
      guard let left = oldSurface else { return }
      let characters = sideCharacters(for: plan)
      surfaces.transact {
        left.setCharacters(characters.left)
        surface.setCharacters(characters.right)
      }
    }
  }

  /// 今の材料から組んだ計画 `plan` のインラインの並びの、変わった字。
  func inlineCharacters(for plan: RowPlan) -> DiffRows.InlineCharacters {
    switch plan {
    case .twoWay: DiffRows.inlineCharacters(twoWayPairs)
    case .layered(let layers, _):
      DiffRows.layeredInlineCharacters(layers.segments, layeredPairs)
    }
  }

  /// 今の材料から組んだ計画 `plan` の並びの、左右の面の範囲。
  func sideCharacters(for plan: RowPlan) -> DiffRows.SideCharacters {
    switch plan {
    case .twoWay: DiffRows.sideCharacters(twoWayPairs)
    case .layered(let layers, _):
      DiffRows.layeredSideCharacters(layers.segments, layeredPairs)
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
