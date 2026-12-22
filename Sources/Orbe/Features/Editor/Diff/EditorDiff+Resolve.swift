import Foundation
import OrbeEditorCore

/// 作り直しと裏計算——出どころの答えに従って 2 層・3 層の側と行の比べを揃え、時点整合を守って 1 回の取引で適用する。
extension EditorDiff {
  func sourcesDidChange() {
    stale = true
    guard presented != nil else { return }
    refresh()
  }

  /// 本文変化で再構築するのは、底を持たない文書 diff（丸ごと置換・`DU`）、行選択保持中の同ハンク書き換え、および両側実在の
  /// 空ファイル⇄非空 1 行遷移でのステージ構成変化。
  func documentTextDidChange() {
    guard presented != nil else { return }
    let hasSelection = currentLineSelection()?.key == id
    let clearsSelection = hasSelection && !planChanged
    let stageModeChanged = applied.map { $0.stage != stageMode(for: $0.plan) } ?? false
    guard needsTextEditRefresh || clearsSelection || stageModeChanged else { return }
    if clearsSelection { planChanged = true }
    if needsTextEditRefresh {
      sourcesDidChange()
    } else {
      surfaces.transact {
        self.applyRows()
      } then: { [weak self] in
        self?.settlePlanChange()
      }
    }
  }

  private var needsTextEditRefresh: Bool {
    switch resolved {
    case .documentReplacing: true
    case .layeredDocument(_, let index, _, let unstagedReplaces, _):
      index == nil || unstagedReplaces
    default: false
    }
  }

  /// 今の版の本文の状態から中身・側・行の比べを作り直し、見せていれば並びを置く。
  func refresh() {
    surfaces.transact {
      stale = false
      resolve()
      applyRows()
      settleSurfaces()
      if case .unavailable = content { failReveals() }
    } then: { [weak self] in
      self?.settlePlanChange()
    }
  }

  /// 出どころの答えに従って両側と行の比べを今の材料に合わせる（揃わない間は、前の材料のまま）。表示できなければ理由を置く。
  private func resolve() {
    let prevRevisions = revisionsComputing
    let prevStaged = stagedComputing
    let prevLayeredRevisions = layeredRevisionsComputing
    revisionsComputing = nil
    stagedComputing = nil
    layeredRevisionsComputing = nil
    pending = false
    let resolution = source.resolve()
    if case .unavailable = resolved { setResolved(.none) }
    switch resolution {
    case .wait:
      pending = true
    case .unavailable(let reason):
      setResolved(.unavailable(reason))
      clearApplied()
    case .document(let base):
      setOld(base)
      setResolved(.document(base: base))
    case .documentReplacing(let old, let isSubmodule):
      setOld(old)
      setResolved(.documentReplacing(isSubmodule: isSubmodule))
    case .revisionsReplacing(let texts, let isSubmodule):
      swapRevisions(texts, lineDiff: false, isSubmodule: isSubmodule) { old, new in
        LineComparison(hunks: [
          LineHunk(old: 0..<DiffRows.Side(old).lines, new: 0..<DiffRows.Side(new).lines)
        ])
      }
    case .revisions(let texts, let isSubmodule):
      resolveRevisions(
        RevisionSpec(texts: texts, isSubmodule: isSubmodule), previous: prevRevisions)
    case .layeredDocument(let spec):
      resolveLayeredDocument(spec, previousStaged: prevStaged)
    case .layeredRevisions(let spec):
      resolveLayeredRevisions(spec, previous: prevLayeredRevisions)
    }
  }

  private func resolveRevisions(_ spec: RevisionSpec, previous computing: RevisionSpec?) {
    if case .revisions(let made, _, true, let wasSubmodule) = resolved,
      made == spec.texts, wasSubmodule == spec.isSubmodule
    {
      return
    }
    if Self.diffsInPlace(spec.texts) {
      swapRevisions(spec.texts, lineDiff: true, isSubmodule: spec.isSubmodule) {
        DiffRows.comparison(old: $0, new: $1)
      }
      return
    }
    pending = true
    revisionsComputing = spec
    if spec != computing { requestRevisionComparison(spec) }
  }

  /// 3 層文書の解決——`HEAD ↔ index` の行の比べを `document.comparison` と並列先行起動し、
  /// 両方が揃うまで `setOld` も面差し替えもせず前の整合状態を維持する。
  private func resolveLayeredDocument(_ spec: LayeredDocument, previousStaged: SideTexts?) {
    guard let index = spec.index else {
      setOld(spec.head)
      let hunks = oldSide.isAbsent ? [] : [LineHunk(old: 0..<oldSide.lines, new: 0..<0)]
      setResolved(
        .layeredDocument(
          head: spec.head, index: nil, staged: LineComparison(hunks: hunks),
          unstagedReplaces: false,
          isSubmodule: spec.isSubmodule))
      return
    }
    let staged =
      spec.stagedReplaces
      ? Self.wholeReplacement(old: spec.head, new: index)
      : obtainStagedComparison(head: spec.head, index: index, previous: previousStaged)
    guard let staged, let document,
      spec.unstagedReplaces || utf8Equal(document.hunksBase(for: .diff), index)
    else {
      pending = true
      return
    }
    setOld(spec.head)
    setResolved(
      .layeredDocument(
        head: spec.head, index: index, staged: staged,
        unstagedReplaces: spec.unstagedReplaces, isSubmodule: spec.isSubmodule))
  }

  /// 3 層版（`AD`・`MD`・サブモジュール 3 層等）の解決。
  /// 片側 nil や丸ごと置換だけで O(1) 計算できる場合のみ同期解決し、行の比べが要る場合は裏スレッドで両層を揃える。
  private func resolveLayeredRevisions(
    _ spec: LayeredRevisions, previous computing: LayeredRevisions?
  ) {
    if case .layeredRevisions(let made, _) = resolved, made == spec { return }
    let staged = immediateComparison(
      old: spec.head, new: spec.index, replaces: spec.stagedReplaces, usesStagedCache: true)
    let unstaged = immediateComparison(
      old: spec.index, new: spec.worktree, replaces: spec.unstagedReplaces, usesStagedCache: false)
    if let staged, let unstaged {
      let indexSide = DiffStage.SideText(spec.index)
      let layers = RevisionLayers(
        staged: staged, unstaged: unstaged,
        stagedIndexValidLimit: spec.head == nil ? indexSide.oneSidedLimit : nil)
      applyLayeredRevisions(spec, layers: layers, indexSide: indexSide)
      return
    }
    pending = true
    layeredRevisionsComputing = spec
    if spec != computing { requestRevisionLayers(spec) }
  }

  /// `LineDiff` を走らせず O(1) で得られる比べ（丸ごと置換・片側 nil・キャッシュ一致）。
  private func immediateComparison(
    old: String?, new: String?, replaces: Bool, usesStagedCache: Bool
  ) -> LineComparison? {
    if replaces || old == nil || new == nil {
      return Self.wholeReplacement(old: old, new: new)
    }
    if usesStagedCache, let cached = stagedComparisonCache,
      cached.texts == SideTexts(old: old, new: new)
    {
      return cached.comparison
    }
    return nil
  }

  /// `head ↔ index` の行の比べをキャッシュ・同期 O(1)・裏計算の順で得る。未計算なら裏計算を先行起動して nil を返す。
  private func obtainStagedComparison(
    head: String?, index: String, previous computing: SideTexts?
  ) -> LineComparison? {
    let pair = SideTexts(old: head, new: index)
    if case .layeredDocument(let h, let i, let staged, _, _) = resolved,
      utf8Equal(h, head), utf8Equal(i, index)
    {
      return staged
    }
    if let cached = stagedComparisonCache, cached.texts == pair {
      return cached.comparison
    }
    if Self.diffsInPlace(pair) {
      let comparison = Self.wholeReplacement(old: head, new: index)
      stagedComparisonCache = (pair, comparison)
      return comparison
    }
    stagedComputing = pair
    if pair != computing { requestStagedComparison(pair) }
    return nil
  }

  private func requestRevisionComparison(_ spec: RevisionSpec) {
    let texts = spec.texts
    Task.detached(priority: .userInitiated) { [weak self] in
      let comparison = DiffRows.comparison(
        old: texts.old.map(TextRope.init), new: texts.new.map(TextRope.init))
      await MainActor.run { [weak self] in
        guard let self, revisionsComputing == spec else { return }
        revisionsComputing = nil
        pending = false
        surfaces.transact {
          self.swapRevisions(texts, lineDiff: true, isSubmodule: spec.isSubmodule) { _, _ in
            comparison
          }
          self.applyRows()
          self.settleSurfaces()
        }
      }
    }
  }

  private func requestStagedComparison(_ texts: SideTexts) {
    Task.detached(priority: .userInitiated) { [weak self] in
      let comparison = DiffRows.comparison(
        old: texts.old.map(TextRope.init), new: texts.new.map(TextRope.init))
      await MainActor.run { [weak self] in
        guard let self, stagedComputing == texts else { return }
        stagedComputing = nil
        stagedComparisonCache = (texts, comparison)
        guard presented != nil else { return }
        refresh()
      }
    }
  }

  private func requestRevisionLayers(_ spec: LayeredRevisions) {
    Task.detached(priority: .userInitiated) { [weak self] in
      let staged =
        spec.stagedReplaces || spec.head == nil || spec.index == nil
        ? Self.wholeReplacement(old: spec.head, new: spec.index)
        : DiffRows.comparison(
          old: spec.head.map(TextRope.init), new: spec.index.map(TextRope.init))
      let unstaged =
        spec.unstagedReplaces || spec.index == nil || spec.worktree == nil
        ? Self.wholeReplacement(old: spec.index, new: spec.worktree)
        : DiffRows.comparison(
          old: spec.index.map(TextRope.init), new: spec.worktree.map(TextRope.init))
      let indexSide = DiffStage.SideText(spec.index)
      let layers = RevisionLayers(
        staged: staged, unstaged: unstaged,
        stagedIndexValidLimit: spec.head == nil ? indexSide.oneSidedLimit : nil)
      await MainActor.run { [weak self] in
        guard let self, layeredRevisionsComputing == spec else { return }
        layeredRevisionsComputing = nil
        pending = false
        surfaces.transact {
          self.applyLayeredRevisions(spec, layers: layers, indexSide: indexSide)
          self.applyRows()
          self.settleSurfaces()
        }
      }
    }
  }

  private func applyLayeredRevisions(
    _ spec: LayeredRevisions, layers: RevisionLayers, indexSide: DiffStage.SideText
  ) {
    let keepsOld = utf8Equal(oldSource, .some(spec.head))
    setOld(spec.head)
    setNewRevision(spec.worktree, keepsOld: keepsOld)
    setResolved(.layeredRevisions(spec, layers: layers), indexSide: indexSide)
  }

  private static func diffsInPlace(_ texts: SideTexts) -> Bool {
    texts.old == nil || texts.new == nil
  }

  nonisolated static func lineCount(of text: String?) -> Int {
    guard let text else { return 0 }
    var count = 1
    for byte in text.utf8 where byte == 0x0A { count += 1 }
    return count
  }

  /// 丸ごとの置き換え（両側の全部の行の区間 1 つ。対は持たない）。
  private nonisolated static func wholeReplacement(old: String?, new: String?) -> LineComparison {
    let oldLines = lineCount(of: old)
    let newLines = lineCount(of: new)
    guard oldLines > 0 || newLines > 0 else { return LineComparison() }
    return LineComparison(hunks: [LineHunk(old: 0..<oldLines, new: 0..<newLines)])
  }

  private func swapRevisions(
    _ texts: SideTexts, lineDiff: Bool, isSubmodule: Bool,
    comparison: (_ old: TextRope?, _ new: TextRope?) -> LineComparison
  ) {
    let keepsOld = utf8Equal(oldSource, .some(texts.old))
    setOld(texts.old)
    setNewRevision(texts.new, keepsOld: keepsOld)
    let made = comparison(
      oldSide.isAbsent ? nil : old?.text, newRevisionSide.isAbsent ? nil : newRevision?.text)
    setResolved(
      .revisions(texts: texts, comparison: made, lineDiff: lineDiff, isSubmodule: isSubmodule))
  }
}
