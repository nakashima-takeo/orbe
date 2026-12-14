import Foundation
import OrbeEditorCore

/// 作り直しと裏計算——出どころの答えに従って 2 層・3 層の側と行差分を揃え、時点整合を守って 1 回の取引で適用する。
extension EditorDiff {
  /// 今の版の本文の状態から中身・側・行差分を作り直し、見せていれば並びを置く。
  func refresh() {
    surfaces.transact {
      stale = false
      let hadPlan = appliedPlan != nil
      let next = resolve()
      if next != content {
        content = next
        if next != .ready { dropOldSurface() }
        surfacesChanged = true
      }
      if case .unavailable = content {
        if hadPlan { planChanged = true }
      } else {
        applyRows()
      }
      settleSurfaces()
      if case .unavailable = content { failReveals() }
    } then: { [weak self] in
      self?.settlePlanChange()
    }
  }

  /// 出どころの答えに従って両側と並びを今の材料に合わせ、中身を決める。
  private func resolve() -> Content {
    let prevRevisions = revisionsComputing
    let prevStaged = stagedComputing
    let prevLayeredRevisions = layeredRevisionsComputing
    revisionsComputing = nil
    stagedComputing = nil
    layeredRevisionsComputing = nil
    pending = false
    let resolution = source.resolve()
    let waiting: Content = content == .ready ? .ready : .loading
    switch resolution {
    case .wait:
      pending = true
      return waiting
    case .unavailable(let reason):
      setResolved(.none)
      appliedPlan = nil
      appliedStageMode = nil
      gutterActions = []
      return .unavailable(reason)
    case .document(let base):
      setOld(base)
      setResolved(.document(base: base))
      return .ready
    case .documentReplacing(let old, let isSubmodule):
      setOld(old)
      setResolved(.documentReplacing(isSubmodule: isSubmodule))
      return .ready
    case .revisionsReplacing(let texts, let isSubmodule):
      swapRevisions(texts, lineDiff: false, isSubmodule: isSubmodule) { old, new in
        [LineHunk(old: 0..<DiffRows.Side(old).lines, new: 0..<DiffRows.Side(new).lines)]
      }
      return .ready
    case .revisions(let texts, let isSubmodule):
      return resolveRevisions(
        RevisionSpec(texts: texts, isSubmodule: isSubmodule), previous: prevRevisions,
        waiting: waiting)
    case .layeredDocument(let spec):
      return resolveLayeredDocument(spec, previousStaged: prevStaged, waiting: waiting)
    case .layeredRevisions(let spec):
      return resolveLayeredRevisions(spec, previous: prevLayeredRevisions, waiting: waiting)
    }
  }

  private func resolveRevisions(
    _ spec: RevisionSpec, previous computing: RevisionSpec?, waiting: Content
  ) -> Content {
    if case .revisions(let made, _, true, let wasSubmodule) = resolved,
      made == spec.texts, wasSubmodule == spec.isSubmodule
    {
      return .ready
    }
    if Self.diffsInPlace(spec.texts) {
      swapRevisions(spec.texts, lineDiff: true, isSubmodule: spec.isSubmodule) {
        DiffRows.hunks(old: $0, new: $1, limit: Self.hunkLimit)
      }
      return .ready
    }
    pending = true
    revisionsComputing = spec
    if spec != computing { requestRevisionHunks(spec) }
    return waiting
  }

  /// 3 層文書の解決——`HEAD ↔ index` の行差分を `document.hunks` と並列先行起動し、
  /// 両方が揃うまで `setOld` も面差し替えもせず前の整合状態を維持する。
  private func resolveLayeredDocument(
    _ spec: LayeredDocument, previousStaged: SideTexts?, waiting: Content
  ) -> Content {
    guard let index = spec.index else {
      setOld(spec.head)
      let stagedHunks = oldSide.isAbsent ? [] : [LineHunk(old: 0..<oldSide.lines, new: 0..<0)]
      setResolved(
        .layeredDocument(
          head: spec.head, index: nil, stagedHunks: stagedHunks, unstagedReplaces: false,
          isSubmodule: spec.isSubmodule))
      return .ready
    }
    let stagedHunks: [LineHunk]?
    if spec.stagedReplaces {
      stagedHunks = Self.wholeReplaceHunks(old: spec.head, new: index)
    } else {
      stagedHunks = obtainStagedHunks(head: spec.head, index: index, previous: previousStaged)
    }
    guard let stagedHunks, let document,
      spec.unstagedReplaces || utf8Equal(document.hunksBase, index)
    else {
      pending = true
      return waiting
    }
    setOld(spec.head)
    setResolved(
      .layeredDocument(
        head: spec.head, index: index, stagedHunks: stagedHunks,
        unstagedReplaces: spec.unstagedReplaces, isSubmodule: spec.isSubmodule))
    return .ready
  }

  /// 3 層版（`AD`・`MD`・サブモジュール 3 層等）の解決。
  /// 片側 nil や丸ごと置換だけで O(1) 計算できる場合のみ同期解決し、行差分が要る場合は裏スレッドで両層を揃える。
  private func resolveLayeredRevisions(
    _ spec: LayeredRevisions, previous computing: LayeredRevisions?, waiting: Content
  ) -> Content {
    if case .layeredRevisions(let made, _) = resolved, made == spec { return .ready }
    let staged = immediateHunks(
      old: spec.head, new: spec.index, replaces: spec.stagedReplaces, usesStagedCache: true)
    let unstaged = immediateHunks(
      old: spec.index, new: spec.worktree, replaces: spec.unstagedReplaces, usesStagedCache: false)
    if let staged, let unstaged {
      let indexSide = DiffStage.SideText(spec.index)
      let segments = DiffLayers.merge(
        staged: staged, unstaged: unstaged,
        stagedIndexValidLimit: spec.head == nil ? indexSide.oneSidedLimit : nil)
      applyLayeredRevisions(spec, segments: segments, indexSide: indexSide)
      return .ready
    }
    pending = true
    layeredRevisionsComputing = spec
    if spec != computing { requestLayeredRevisionSegments(spec) }
    return waiting
  }

  /// `LineDiff` を走らせず O(1) で得られるハンク列（丸ごと置換・片側 nil・キャッシュ一致）。
  private func immediateHunks(
    old: String?, new: String?, replaces: Bool, usesStagedCache: Bool
  ) -> [LineHunk]? {
    if replaces || old == nil || new == nil {
      return Self.wholeReplaceHunks(old: old, new: new)
    }
    if usesStagedCache, let cached = stagedHunksCache,
      cached.texts == SideTexts(old: old, new: new)
    {
      return cached.hunks
    }
    return nil
  }

  /// `head ↔ index` の行差分をキャッシュ・同期 O(1)・裏計算の順で得る。未計算なら裏計算を先行起動して nil を返す。
  private func obtainStagedHunks(
    head: String?, index: String, previous computing: SideTexts?
  ) -> [LineHunk]? {
    let pair = SideTexts(old: head, new: index)
    if case .layeredDocument(let h, let i, let hunks, _, _) = resolved,
      utf8Equal(h, head), utf8Equal(i, index)
    {
      return hunks
    }
    if let cached = stagedHunksCache, cached.texts == pair {
      return cached.hunks
    }
    if Self.diffsInPlace(pair) {
      let hunks = Self.wholeReplaceHunks(old: head, new: index)
      stagedHunksCache = (pair, hunks)
      return hunks
    }
    stagedComputing = pair
    if pair != computing { requestStagedHunks(pair) }
    return nil
  }

  private func requestRevisionHunks(_ spec: RevisionSpec) {
    let limit = Self.hunkLimit
    let texts = spec.texts
    Task.detached(priority: .userInitiated) { [weak self] in
      let hunks = DiffRows.hunks(
        old: texts.old.map(TextRope.init), new: texts.new.map(TextRope.init), limit: limit)
      await MainActor.run { [weak self] in
        guard let self, revisionsComputing == spec else { return }
        revisionsComputing = nil
        pending = false
        surfaces.transact {
          self.swapRevisions(texts, lineDiff: true, isSubmodule: spec.isSubmodule) { _, _ in hunks }
          if self.content != .ready {
            self.content = .ready
            self.surfacesChanged = true
          }
          self.applyRows()
          self.settleSurfaces()
        }
      }
    }
  }

  private func requestStagedHunks(_ texts: SideTexts) {
    let limit = Self.hunkLimit
    Task.detached(priority: .userInitiated) { [weak self] in
      let hunks = DiffRows.hunks(
        old: texts.old.map(TextRope.init), new: texts.new.map(TextRope.init), limit: limit)
      await MainActor.run { [weak self] in
        guard let self, stagedComputing == texts else { return }
        stagedComputing = nil
        stagedHunksCache = (texts, hunks)
        guard presented != nil else { return }
        refresh()
      }
    }
  }

  private func requestLayeredRevisionSegments(_ spec: LayeredRevisions) {
    let limit = Self.hunkLimit
    Task.detached(priority: .userInitiated) { [weak self] in
      let staged =
        spec.stagedReplaces || spec.head == nil || spec.index == nil
        ? Self.wholeReplaceHunks(old: spec.head, new: spec.index)
        : DiffRows.hunks(
          old: spec.head.map(TextRope.init), new: spec.index.map(TextRope.init), limit: limit)
      let unstaged =
        spec.unstagedReplaces || spec.index == nil || spec.worktree == nil
        ? Self.wholeReplaceHunks(old: spec.index, new: spec.worktree)
        : DiffRows.hunks(
          old: spec.index.map(TextRope.init), new: spec.worktree.map(TextRope.init), limit: limit)
      let indexSide = DiffStage.SideText(spec.index)
      let segments = DiffLayers.merge(
        staged: staged, unstaged: unstaged,
        stagedIndexValidLimit: spec.head == nil ? indexSide.oneSidedLimit : nil)
      await MainActor.run { [weak self] in
        guard let self, layeredRevisionsComputing == spec else { return }
        layeredRevisionsComputing = nil
        pending = false
        surfaces.transact {
          self.applyLayeredRevisions(spec, segments: segments, indexSide: indexSide)
          if self.content != .ready {
            self.content = .ready
            self.surfacesChanged = true
          }
          self.applyRows()
          self.settleSurfaces()
        }
      }
    }
  }

  private func applyLayeredRevisions(
    _ spec: LayeredRevisions, segments: [DiffLayers.Segment], indexSide: DiffStage.SideText
  ) {
    let keepsOld = utf8Equal(oldSource, .some(spec.head))
    setOld(spec.head)
    setNewRevision(spec.worktree, keepsOld: keepsOld)
    setResolved(.layeredRevisions(spec, segments: segments), indexSide: indexSide)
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

  private nonisolated static func wholeReplaceHunks(old: String?, new: String?) -> [LineHunk] {
    let oldLines = lineCount(of: old)
    let newLines = lineCount(of: new)
    guard oldLines > 0 || newLines > 0 else { return [] }
    return [LineHunk(old: 0..<oldLines, new: 0..<newLines)]
  }

  private func swapRevisions(
    _ texts: SideTexts, lineDiff: Bool, isSubmodule: Bool,
    hunks: (_ old: TextRope?, _ new: TextRope?) -> [LineHunk]
  ) {
    let keepsOld = utf8Equal(oldSource, .some(texts.old))
    setOld(texts.old)
    setNewRevision(texts.new, keepsOld: keepsOld)
    let made = hunks(
      oldSide.isAbsent ? nil : old?.text, newRevisionSide.isAbsent ? nil : newRevision?.text)
    setResolved(
      .revisions(texts: texts, hunks: made, lineDiff: lineDiff, isSubmodule: isSubmodule))
  }
}
