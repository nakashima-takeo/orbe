import OrbeEditorCore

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

  func inlineCharacters(for plan: RowPlan) -> DiffRows.InlineCharacters {
    switch plan {
    case .twoWay: DiffRows.inlineCharacters(twoWayPairs)
    case .layered(let layers, _):
      DiffRows.layeredInlineCharacters(layers.segments, layeredPairs)
    }
  }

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
