import OrbeEditorCore

/// 並びの計画——今の材料から組む。材料が揃っていなければ組めない。
extension EditorDiff {
  /// 載っている並びが、今の材料から組む並びと同じ。
  var appliedIsCurrent: Bool {
    guard let applied, let plan = buildRowPlan() else { return false }
    return applied.plan == plan && applied.stage == stageMode(for: plan)
  }

  /// 今の解決状態と本文から整合する並び計画を組む（整合していなければ nil）。
  func buildRowPlan() -> RowPlan? {
    switch resolved {
    case .none, .unavailable:
      return nil
    case .document(let base):
      guard let document, utf8Equal(document.hunksBase, base) else { return nil }
      return .twoWay(hunks: document.hunks, newSide: DiffRows.Side(document.text))
    case .documentReplacing:
      guard let document else { return nil }
      let side = DiffRows.Side(document.text)
      return .twoWay(hunks: [LineHunk(old: 0..<oldSide.lines, new: 0..<side.lines)], newSide: side)
    case .revisions(_, let comparison, _, _):
      return .twoWay(hunks: comparison.hunks, newSide: newRevisionSide)
    case .layeredDocument(_, let index, let staged, let unstagedReplaces, _):
      guard let document else { return nil }
      let side = DiffRows.Side(document.text)
      let unstagedHunks: [LineHunk]
      if let index {
        if unstagedReplaces {
          unstagedHunks = [LineHunk(old: 0..<Self.lineCount(of: index), new: 0..<side.lines)]
        } else {
          guard utf8Equal(document.hunksBase, index) else { return nil }
          unstagedHunks = document.hunks
        }
      } else {
        unstagedHunks = side.isAbsent ? [] : [LineHunk(old: 0..<0, new: 0..<side.lines)]
      }
      return .layered(
        segments: DiffLayers.merge(
          staged: staged.hunks, unstaged: unstagedHunks,
          stagedIndexValidLimit: oldSide.isAbsent ? layeredIndexSide.oneSidedLimit : nil),
        newSide: side)
    case .layeredRevisions(_, let layers):
      return .layered(segments: layers.segments, newSide: newRevisionSide)
    }
  }
}
