import OrbeEditorCore

/// 3 層差分の行の対応——変更区間を分解した小区間と、2 つの行の比べ（`HEAD → index` と `index → 作業ツリー`）の行の対応。
struct LayeredCorrespondence: Equatable {
  let segments: [DiffLayers.Segment]
  let staged: LineCorrespondence
  let unstaged: LineCorrespondence

  /// 2 つの比べの結果の対応（`stagedIndexValidLimit` は `DiffLayers.merge` へ渡す）。
  init(staged: LineComparison, unstaged: LineComparison, stagedIndexValidLimit: Int?) {
    self.init(
      segments: DiffLayers.merge(
        staged: staged.hunks, unstaged: unstaged.hunks,
        stagedIndexValidLimit: stagedIndexValidLimit),
      staged: LineCorrespondence(staged), unstaged: LineCorrespondence(unstaged))
  }

  init(
    segments: [DiffLayers.Segment], staged: LineCorrespondence, unstaged: LineCorrespondence
  ) {
    self.segments = segments
    self.staged = staged
    self.unstaged = unstaged
  }
}
