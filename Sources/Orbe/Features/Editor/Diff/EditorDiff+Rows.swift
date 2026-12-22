import Foundation
import OrbeEditorCore

/// 並び——見せている見せ方の見え方を面に載せる。すべての読み手が `RowPlan` の網羅 `switch` を通る。
extension EditorDiff {
  /// 見せている見せ方の見え方を面に載せる（並列なら古い側の面を用意して結ぶ）。
  func applyRows(then settled: (() -> Void)? = nil) {
    guard let mode = presented, content == .ready, let surface = newSurface, let old,
      let plan = buildRowPlan()
    else { return }
    let nextStageMode = stageMode(for: plan)
    let changed = appliedPlan != plan || appliedStageMode != nextStageMode
    appliedPlan = plan
    appliedStageMode = nextStageMode
    if changed { planChanged = true }
    let notes = comments?.notes(shown: shownRevisionTexts) ?? DiffRows.Notes()
    let folds = foldRows(plan.changeHunks, newSide: plan.newSide, notes: notes)
    let stage = stageContext(mode: nextStageMode, clearingSelection: planChanged)
    gutterActions = []
    var left: (any TextSurface)?
    let context = ApplyContext(
      mode: mode, notes: notes, folds: folds, stage: stage, old: old, surface: surface)
    surfaces.transact {
      switch plan {
      case .twoWay(let hunks, let newSide):
        left = applyTwoWay(hunks: hunks, newSide: newSide, context)
      case .layered(let segments, let newSide):
        left = applyLayered(segments: segments, newSide: newSide, context)
      }
      comments?.place(old: left, new: surface)
    } then: { [weak self] in
      guard let self else { return }
      comments?.settlePlacing()
      if presented == mode, newSurface === surface {
        placeFirstView(on: surface)
        revealRequested()
        sendVisibleRemovedLines(on: surface)
      }
      settlePlanChange()
      settled?()
    }
  }

  private struct ApplyContext {
    let mode: Mode
    let notes: DiffRows.Notes
    let folds: [DiffFolds.Fold]
    let stage: DiffStage.Context?
    let old: RevisionDocument
    let surface: any TextSurface
  }

  private func applyTwoWay(
    hunks: [LineHunk], newSide: DiffRows.Side, _ c: ApplyContext
  ) -> (any TextSurface)? {
    switch c.mode {
    case .inline:
      applyTwoWayInline(hunks: hunks, newSide: newSide, c)
      return nil
    case .side:
      return applyTwoWaySide(hunks: hunks, newSide: newSide, c)
    }
  }

  private func applyTwoWayInline(hunks: [LineHunk], newSide: DiffRows.Side, _ c: ApplyContext) {
    var rows: SurfaceRows
    if let stage = c.stage {
      let built = DiffRows.stagedInline(hunks, new: newSide, folds: c.folds, stage: stage)
      rows = built.rows
      gutterActions = built.actions
      rows.actionGutterTarget = self
      rows.numberSelectTarget = self
    } else {
      rows = DiffRows.inline(hunks, new: newSide, notes: c.notes, folds: c.folds)
    }
    rows.sources = [c.old]
    rows.leadingMarkTarget = comments
    rows.foldTarget = self
    let presentation =
      comments != nil
      ? DiffStyle.pullRequestInline : (usesStageGutter ? DiffStyle.changesInline : DiffStyle.inline)
    look(
      presentation, rows, band: DiffFoldBand.labeled(surfaces.language()),
      absent: newSide.isAbsent
    ).apply(to: c.surface)
  }

  private func applyTwoWaySide(hunks: [LineHunk], newSide: DiffRows.Side, _ c: ApplyContext)
    -> (any TextSurface)?
  {
    var rows: (left: SurfaceRows, right: SurfaceRows)
    if let stage = c.stage {
      let built = DiffRows.stagedSide(
        hunks, old: oldSide, new: newSide, folds: c.folds, stage: stage)
      rows = (built.left, built.right)
      gutterActions = built.actions
      rows.left.actionGutterTarget = self
      rows.left.numberSelectTarget = self
      rows.right.numberSelectTarget = self
    } else {
      rows = DiffRows.side(hunks, old: oldSide, new: newSide, notes: c.notes, folds: c.folds)
    }
    rows.left.leadingMarkTarget = comments
    rows.right.leadingMarkTarget = comments
    rows.left.foldTarget = self
    rows.right.foldTarget = self
    let leftStyle =
      comments != nil
      ? DiffStyle.pullRequestSide : (usesStageGutter ? DiffStyle.changesSideLeft : DiffStyle.side)
    let rightStyle =
      comments != nil
      ? DiffStyle.pullRequestSide : (usesStageGutter ? DiffStyle.changesSideRight : DiffStyle.side)
    let left = oldSurface ?? makeOldSurface()
    if let left {
      look(
        leftStyle, rows.left, band: DiffFoldBand.labeled(surfaces.language()),
        absent: oldSide.isAbsent
      ).apply(to: left)
    }
    look(rightStyle, rows.right, band: DiffFoldBand.plain, absent: newSide.isAbsent)
      .apply(to: c.surface)
    if let left, oldSurface == nil {
      oldSurface = left
      surfacesChanged = true
    }
    return left
  }

  private func applyLayered(
    segments: [DiffLayers.Segment], newSide: DiffRows.Side, _ c: ApplyContext
  ) -> (any TextSurface)? {
    let hasOverlap = segments.contains {
      if case .overlap = $0.kind { return true }
      return false
    }
    let middle = hasOverlap ? ensureMiddle() : self.middle
    switch c.mode {
    case .inline:
      applyLayeredInline(segments: segments, newSide: newSide, middle: middle, c)
      return nil
    case .side:
      return applyLayeredSide(segments: segments, newSide: newSide, middle: middle, c)
    }
  }

  private func applyLayeredInline(
    segments: [DiffLayers.Segment], newSide: DiffRows.Side, middle: RevisionDocument?,
    _ c: ApplyContext
  ) {
    var rows: SurfaceRows
    if let stage = c.stage {
      let built = DiffRows.stagedLayeredInline(segments, new: newSide, folds: c.folds, stage: stage)
      rows = built.rows
      gutterActions = built.actions
      rows.actionGutterTarget = self
      rows.numberSelectTarget = self
    } else {
      rows = DiffRows.layeredInline(segments, new: newSide, folds: c.folds)
    }
    rows.sources = middle.map { [c.old, $0] } ?? [c.old]
    rows.foldTarget = self
    let language = surfaces.language()
    look(
      usesStageGutter ? DiffStyle.changesLayeredInline : DiffStyle.layeredInline, rows,
      band: DiffFoldBand.labeled(language),
      rowBands: DiffStepBand.bands(language: language, mode: .inline, editable: document != nil),
      absent: newSide.isAbsent
    ).apply(to: c.surface)
  }

  private func applyLayeredSide(
    segments: [DiffLayers.Segment], newSide: DiffRows.Side, middle: RevisionDocument?,
    _ c: ApplyContext
  ) -> (any TextSurface)? {
    var rows: (left: SurfaceRows, right: SurfaceRows)
    if let stage = c.stage {
      let built = DiffRows.stagedLayeredSide(
        segments, old: oldSide, new: newSide, folds: c.folds, stage: stage)
      rows = (built.left, built.right)
      gutterActions = built.actions
      rows.left.actionGutterTarget = self
      rows.left.numberSelectTarget = self
      rows.right.numberSelectTarget = self
    } else {
      rows = DiffRows.layeredSide(segments, old: oldSide, new: newSide, folds: c.folds)
    }
    let sources: [any SurfaceRowSource] = middle.map { [$0] } ?? []
    rows.left.sources = sources
    rows.right.sources = sources
    rows.left.foldTarget = self
    rows.right.foldTarget = self
    let language = surfaces.language()
    let left = oldSurface ?? makeOldSurface()
    if let left {
      look(
        usesStageGutter ? DiffStyle.changesLayeredSideLeft : DiffStyle.layeredSideLeft, rows.left,
        band: DiffFoldBand.labeled(language),
        rowBands: DiffStepBand.bands(language: language, mode: .side, editable: document != nil),
        absent: oldSide.isAbsent
      ).apply(to: left)
    }
    look(
      usesStageGutter ? DiffStyle.changesSideRight : DiffStyle.layeredSideRight, rows.right,
      band: DiffFoldBand.plain, rowBands: DiffStepBand.plain, absent: newSide.isAbsent
    ).apply(to: c.surface)
    if let left, oldSurface == nil {
      oldSurface = left
      surfacesChanged = true
    }
    return left
  }

  /// 見せている面の見えている範囲が変わった（インラインでは古い側、3 層では中間の見えている行も先に色付けする）。
  func viewportDidChange() {
    guard presented != nil, let surface = newSurface else { return }
    if placement != .placed || carried != nil { placeFirstView(on: surface) }
    if surfacesAreSized { revealRequested() }
    sendVisibleRemovedLines(on: surface)
  }

  func hunksDidChange(_ change: EditorDocument.HunksChange) {
    switch change {
    case .changed:
      sourcesDidChange()
    case .arrived:
      guard presented != nil, !stale, let document, document.hunksAreCurrent,
        let surface = newSurface, placement != .placed || carried != nil
      else { return }
      placeFirstView(on: surface)
    }
  }

  /// 見えている範囲から、差し込み行の出どころ（古い側・3 層の中間）の色付け優先行を渡す。
  func sendVisibleRemovedLines(on surface: any TextSurface) {
    guard let mode = presented, let plan = appliedPlan else { return }
    let viewport = surface.viewport
    let top = surface.lineRow(of: viewport.top)
    let count = Int(viewport.visibleLines.rounded(.up))
    switch plan {
    case .twoWay(let hunks, _):
      guard mode == .inline, let old else { return }
      old.setVisible(lines: DiffRows.oldLines(from: top, runs: viewport.lines, count: count, hunks))
    case .layered(let segments, _):
      if mode == .inline, let old {
        old.setVisible(
          lines: DiffRows.layeredOldLines(from: top, runs: viewport.lines, count: count, segments))
      }
      if let middle {
        middle.setVisible(
          lines: DiffRows.layeredIndexLines(
            from: top, runs: viewport.lines, count: count, segments, side: mode == .side))
      }
    }
  }

  private func foldRows(_ hunks: [LineHunk], newSide: DiffRows.Side, notes: DiffRows.Notes)
    -> [DiffFolds.Fold]
  {
    var kept = (old: IndexSet(), new: IndexSet())
    for zone in notes.zones {
      switch zone.version {
      case .old: kept.old.insert(zone.line)
      case .new: kept.new.insert(zone.line)
      }
    }
    if !utf8Equal(folding.old, oldSource) { folding = Folding(old: oldSource) }
    folding.placed = DiffFolds.folds(
      hunks, old: oldSide, new: newSide, opened: folding.opened, kept: kept)
    return folding.placed
  }

  func openFolds(_ lines: [Range<Int>]) {
    for range in lines { folding.opened.insert(integersIn: range) }
    onFoldsOpen?(folding)
    applyRows()
  }

  func placeFirstView(on surface: any TextSurface) {
    switch placement {
    case .placed:
      guard surfacesAreSized else { return }
      carryTop(to: surface)
    case .catchingUp, .sizing:
      guard placement == .sizing || isCaughtUp else { return }
      placement = .sizing
      guard isListed || surfacesAreSized else { return }
      placement = .placed
      if !isListed { revealFirstChange(on: surface) }
      onPresentationChange?()
    }
  }

  /// 見せている面（並列なら左右とも）が大きさを持っている。
  var surfacesAreSized: Bool {
    guard newSurface?.viewport.visibleLines ?? 0 > 0 else { return false }
    return presented != .side || oldSurface?.viewport.visibleLines ?? 0 > 0
  }

  /// 並びが開いた時点に追いついている。
  var isCaughtUp: Bool {
    guard content == .ready, let appliedPlan, !pending, source.isCaughtUp,
      let plan = buildRowPlan()
    else { return false }
    return appliedPlan == plan && appliedStageMode == stageMode(for: plan)
  }

  private func carryTop(to surface: any TextSurface) {
    guard let carried, let plan = appliedPlan else { return }
    self.carried = nil
    guard !isListed || isAtTop() else { return }
    switch carried {
    case .anchor(let anchor):
      let row: LineRow =
        switch plan {
        case .twoWay(let hunks, _):
          DiffRows.lineRow(of: anchor, hunks, side: presented == .side)
        case .layered(let segments, _):
          DiffRows.layeredLineRow(of: anchor, segments, side: presented == .side)
        }
      surface.scroll(to: surface.position(ofLineRow: row))
    case .position(let position):
      surface.scroll(to: position)
    }
  }

  /// 今の解決状態と本文から整合する並び計画を組む（整合していなければ nil）。
  func buildRowPlan() -> RowPlan? {
    switch resolved {
    case .none:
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

  private func look(
    _ presentation: SurfacePresentation, _ rows: SurfaceRows, band: FoldBand,
    rowBands: [RowBand] = [], absent: Bool
  ) -> SurfaceLook {
    var presentation = presentation
    presentation.numbersOwnLines = !absent
    presentation.foldBand = band
    presentation.rowBands = rowBands
    presentation.linkSchemes = id.kind.screen == .pullRequest ? .web : .all
    return SurfaceLook(presentation: presentation, rows: rows)
  }

  private func makeOldSurface() -> (any TextSurface)? {
    guard let old, let surface = surfaces.make() else { return nil }
    old.attach(surface)
    return surface
  }

  private func revealFirstChange(on surface: any TextSurface) {
    guard let first = appliedPlan?.changeHunks.first else { return }
    let lines = first.newLines
    surface.reveal(
      from: lines.lowerBound > 0 ? .lastSegment(of: lines.lowerBound - 1) : .head(of: 0),
      to: RowPosition(line: lines.upperBound), policy: .center)
  }
}

extension EditorDiff: SurfaceFoldTarget {
  func surface(_ surface: any TextSurface, didEnterFolds folds: IndexSet) {
    openFolds(folds.compactMap { $0 < folding.placed.count ? folding.placed[$0].old : nil })
  }

  func surface(_ surface: any TextSurface, didPressFold fold: Int) {
    guard fold < folding.placed.count else { return }
    openFolds([folding.placed[fold].old])
  }
}
