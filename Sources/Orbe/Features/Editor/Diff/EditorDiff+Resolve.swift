import Foundation
import OrbeEditorCore

/// 作り直しと裏計算——出どころの答えに従って 2 層・3 層の側と行差分を揃え、時点整合を守って 1 回の取引で適用する。
extension EditorDiff {
  /// 今の版の本文の状態から中身・側・行差分を作り直し、見せていれば並びを置く。
  func refresh() {
    surfaces.transact {
      stale = false
      let next = resolve()
      if next != content {
        content = next
        if next != .ready { dropOldSurface() }
        surfacesChanged = true
      }
      applyRows()
      settleSurfaces()
    }
  }

  /// 出どころの答えに従って両側と並びを今の材料に合わせ、中身を決める。
  private func resolve() -> Content {
    let prevRevisions = revisionsComputing
    let prevStaged = stagedComputing
    revisionsComputing = nil
    stagedComputing = nil
    pending = false
    let resolution = source.resolve()
    let waiting: Content = content == .ready ? .ready : .loading
    switch resolution {
    case .wait:
      pending = true
      return waiting
    case .unavailable(let reason):
      resolved = .none
      appliedPlan = nil
      dropMiddle()
      stagedHunksCache = nil
      return .unavailable(reason)
    case .document(let base):
      dropMiddle()
      stagedHunksCache = nil
      setOld(base)
      resolved = .document(base: base)
      return .ready
    case .documentReplacing(let old):
      dropMiddle()
      stagedHunksCache = nil
      setOld(old)
      resolved = .documentReplacing
      return .ready
    case .revisionsReplacing(let texts):
      dropMiddle()
      stagedHunksCache = nil
      swapRevisions(texts, lineDiff: false) { old, new in
        [LineHunk(old: 0..<DiffRows.Side(old).lines, new: 0..<DiffRows.Side(new).lines)]
      }
      return .ready
    case .revisions(let texts):
      dropMiddle()
      stagedHunksCache = nil
      return resolveRevisions(texts, previous: prevRevisions, waiting: waiting)
    case .layeredDocument(let head, let index):
      return resolveLayeredDocument(
        head: head, index: index, previousStaged: prevStaged, waiting: waiting)
    case .layeredRevisions(let head, let index, let worktree):
      return resolveLayeredRevisions(
        head: head, index: index, worktree: worktree, previousStaged: prevStaged, waiting: waiting)
    }
  }

  private func resolveRevisions(
    _ texts: SideTexts, previous computing: SideTexts?, waiting: Content
  ) -> Content {
    if case .revisions(let made, _, true) = resolved, made == texts { return .ready }
    if Self.diffsInPlace(texts) {
      swapRevisions(texts, lineDiff: true) {
        DiffRows.hunks(old: $0, new: $1, limit: Self.hunkLimit)
      }
      return .ready
    }
    pending = true
    revisionsComputing = texts
    if texts != computing { requestRevisionHunks(texts) }
    return waiting
  }

  /// 3 層文書の解決——`HEAD ↔ index` の行差分を `document.hunks` と並列先行起動し、
  /// 両方が揃うまで `setOld` も面差し替えもせず前の整合状態を維持する。
  private func resolveLayeredDocument(
    head: String?, index: String?, previousStaged: SideTexts?, waiting: Content
  ) -> Content {
    guard let index else {
      dropMiddle()
      stagedHunksCache = nil
      setOld(head)
      let stagedHunks = oldSide.isAbsent ? [] : [LineHunk(old: 0..<oldSide.lines, new: 0..<0)]
      resolved = .layeredDocument(head: head, index: nil, stagedHunks: stagedHunks)
      return .ready
    }
    let stagedHunks = obtainStagedHunks(head: head, index: index, previous: previousStaged)
    guard let stagedHunks, let document, document.hunksBase == index else {
      pending = true
      return waiting
    }
    setOld(head)
    if middleSource != index { dropMiddle() }
    resolved = .layeredDocument(head: head, index: index, stagedHunks: stagedHunks)
    return .ready
  }

  /// 3 層版（`AD`・`MD` 等）の解決——`HEAD ↔ index` が揃った時点で 1 回の取引で両側・中間・並びを差し替える。
  private func resolveLayeredRevisions(
    head: String?, index: String, worktree: String?, previousStaged: SideTexts?, waiting: Content
  ) -> Content {
    if case .layeredRevisions(let h, let i, let w, _) = resolved,
      h == head, i == index, w == worktree
    {
      return .ready
    }
    guard let stagedHunks = obtainStagedHunks(head: head, index: index, previous: previousStaged)
    else {
      pending = true
      return waiting
    }
    let keepsOld = oldSource == .some(head)
    setOld(head)
    setNewRevision(worktree, keepsOld: keepsOld)
    if middleSource != index { dropMiddle() }
    let indexRope = TextRope(index)
    let unstagedHunks = DiffRows.hunks(
      old: indexRope, new: newRevisionSide.isAbsent ? nil : newRevision?.text, limit: Self.hunkLimit
    )
    let segments = DiffLayers.merge(staged: stagedHunks, unstaged: unstagedHunks)
    resolved = .layeredRevisions(head: head, index: index, worktree: worktree, segments: segments)
    return .ready
  }

  /// `head ↔ index` の行差分をキャッシュ・同期 O(1)・裏計算の順で得る。未計算なら裏計算を先行起動して nil を返す。
  private func obtainStagedHunks(
    head: String?, index: String, previous computing: SideTexts?
  ) -> [LineHunk]? {
    let pair = SideTexts(old: head, new: index)
    if case .layeredDocument(let h, let i, let hunks) = resolved, h == head, i == index {
      return hunks
    }
    if let cached = stagedHunksCache, cached.texts == pair {
      return cached.hunks
    }
    if Self.diffsInPlace(pair) {
      let hunks = DiffRows.hunks(
        old: head.map(TextRope.init), new: TextRope(index), limit: Self.hunkLimit)
      stagedHunksCache = (pair, hunks)
      return hunks
    }
    stagedComputing = pair
    if pair != computing { requestStagedHunks(pair) }
    return nil
  }

  private func requestRevisionHunks(_ texts: SideTexts) {
    let limit = Self.hunkLimit
    Task.detached(priority: .userInitiated) { [weak self] in
      let hunks = DiffRows.hunks(
        old: texts.old.map(TextRope.init), new: texts.new.map(TextRope.init), limit: limit)
      await MainActor.run { [weak self] in
        guard let self, revisionsComputing == texts else { return }
        revisionsComputing = nil
        pending = false
        surfaces.transact {
          self.swapRevisions(texts, lineDiff: true) { _, _ in hunks }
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

  private static func diffsInPlace(_ texts: SideTexts) -> Bool {
    texts.old == nil || texts.new == nil
  }

  private func swapRevisions(
    _ texts: SideTexts, lineDiff: Bool, hunks: (_ old: TextRope?, _ new: TextRope?) -> [LineHunk]
  ) {
    let keepsOld = oldSource == .some(texts.old)
    setOld(texts.old)
    setNewRevision(texts.new, keepsOld: keepsOld)
    let made = hunks(
      oldSide.isAbsent ? nil : old?.text, newRevisionSide.isAbsent ? nil : newRevision?.text)
    resolved = .revisions(texts: texts, hunks: made, lineDiff: lineDiff)
  }
}
