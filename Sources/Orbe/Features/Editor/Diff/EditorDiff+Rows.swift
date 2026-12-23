import Foundation
import OrbeEditorCore

/// 並び——見せている見せ方の見え方を面に載せる。すべての読み手が `RowPlan` の網羅 `switch` を通る。
extension EditorDiff {
  /// 見せている見せ方の見え方を面に載せ（並列なら古い側の面を用意して結ぶ）、見せられる中身を決め直す。並びを組めなければ、
  /// 載っているものはそのまま。
  func applyRows(then settled: (() -> Void)? = nil) {
    guard let mode = presented else { return }
    guard let surface = newSideSurface, let old, let plan = buildRowPlan() else {
      settleContent()
      return
    }
    let nextStageMode = stageMode(for: plan)
    if applied?.plan != plan || applied?.stage != nextStageMode { planChanged = true }
    applied = Applied(mode: mode, plan: plan, stage: nextStageMode)
    let notes = notes(for: plan)
    let folds = foldRows(plan.changeHunks, newSide: plan.newSide, notes: notes)
    let stage = stageContext(mode: nextStageMode, clearingSelection: planChanged)
    gutterActions = []
    var left: (any TextSurface)?
    let context = ApplyContext(
      mode: mode, plan: plan, notes: notes, folds: folds, stage: stage, old: old, surface: surface)
    surfaces.transact {
      switch plan {
      case .twoWay(let lines, let newSide):
        left = applyTwoWay(lines, newSide: newSide, context)
      case .layered(let layers, let newSide):
        left = applyLayered(layers, newSide: newSide, context)
      }
      comments?.place(old: left, new: surface)
      settleContent()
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

  /// 並びに混ぜる注記（コメントの層を持つのは 2 層の差分だけ）。
  private func notes(for plan: RowPlan) -> DiffRows.Notes {
    switch plan {
    case .twoWay(let lines, _):
      comments?.notes(shown: shownRevisionTexts, lines: lines) ?? DiffRows.Notes()
    case .layered: DiffRows.Notes()
    }
  }

  private struct ApplyContext {
    let mode: Mode
    let plan: RowPlan
    let notes: DiffRows.Notes
    let folds: [DiffFolds.Fold]
    let stage: DiffStage.Context?
    let old: RevisionDocument
    let surface: any TextSurface
  }

  private func applyTwoWay(
    _ lines: LineCorrespondence, newSide: DiffRows.Side, _ c: ApplyContext
  ) -> (any TextSurface)? {
    switch c.mode {
    case .inline:
      applyTwoWayInline(lines, newSide: newSide, c)
      return nil
    case .side:
      return applyTwoWaySide(lines, newSide: newSide, c)
    }
  }

  private func applyTwoWayInline(
    _ lines: LineCorrespondence, newSide: DiffRows.Side, _ c: ApplyContext
  ) {
    var rows: SurfaceRows
    if let stage = c.stage {
      let built = DiffRows.stagedInline(lines, new: newSide, folds: c.folds, stage: stage)
      rows = built.rows
      gutterActions = built.actions
      rows.actionGutterTarget = self
      rows.numberSelectTarget = self
    } else {
      rows = DiffRows.inline(lines, new: newSide, notes: c.notes, folds: c.folds)
    }
    rows.sources = [c.old]
    let made = inlineCharacters(for: c.plan)
    (rows.characters, rows.insertedCharacters) = (made.characters, made.inserted)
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

  private func applyTwoWaySide(
    _ lines: LineCorrespondence, newSide: DiffRows.Side, _ c: ApplyContext
  ) -> (any TextSurface)? {
    var rows: (left: SurfaceRows, right: SurfaceRows)
    if let stage = c.stage {
      let built = DiffRows.stagedSide(
        lines, old: oldSide, new: newSide, folds: c.folds, stage: stage)
      rows = (built.left, built.right)
      gutterActions = built.actions
      rows.left.actionGutterTarget = self
      rows.left.numberSelectTarget = self
      rows.right.numberSelectTarget = self
    } else {
      rows = DiffRows.side(
        lines, old: oldSide, new: newSide, notes: c.notes, folds: c.folds)
    }
    let made = sideCharacters(for: c.plan)
    (rows.left.characters, rows.right.characters) = (made.left, made.right)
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
    _ layers: LayeredCorrespondence, newSide: DiffRows.Side, _ c: ApplyContext
  ) -> (any TextSurface)? {
    let hasOverlap = layers.segments.contains {
      if case .overlap = $0.kind { return true }
      return false
    }
    let middle = hasOverlap ? ensureMiddle() : self.middle
    switch c.mode {
    case .inline:
      applyLayeredInline(layers, newSide: newSide, middle: middle, c)
      return nil
    case .side:
      return applyLayeredSide(layers, newSide: newSide, middle: middle, c)
    }
  }

  private func applyLayeredInline(
    _ layers: LayeredCorrespondence, newSide: DiffRows.Side, middle: RevisionDocument?,
    _ c: ApplyContext
  ) {
    var rows: SurfaceRows
    if let stage = c.stage {
      let built = DiffRows.stagedLayeredInline(
        layers, new: newSide, folds: c.folds, stage: stage)
      rows = built.rows
      gutterActions = built.actions
      rows.actionGutterTarget = self
      rows.numberSelectTarget = self
    } else {
      rows = DiffRows.layeredInline(layers, new: newSide, folds: c.folds)
    }
    rows.sources = middle.map { [c.old, $0] } ?? [c.old]
    let made = inlineCharacters(for: c.plan)
    (rows.characters, rows.insertedCharacters) = (made.characters, made.inserted)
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
    _ layers: LayeredCorrespondence, newSide: DiffRows.Side, middle: RevisionDocument?,
    _ c: ApplyContext
  ) -> (any TextSurface)? {
    var rows: (left: SurfaceRows, right: SurfaceRows)
    if let stage = c.stage {
      let built = DiffRows.stagedLayeredSide(
        layers, old: oldSide, new: newSide, folds: c.folds, stage: stage)
      rows = (built.left, built.right)
      gutterActions = built.actions
      rows.left.actionGutterTarget = self
      rows.left.numberSelectTarget = self
      rows.right.numberSelectTarget = self
    } else {
      rows = DiffRows.layeredSide(
        layers, old: oldSide, new: newSide, folds: c.folds)
    }
    let sources: [any SurfaceRowSource] = middle.map { [$0] } ?? []
    rows.left.sources = sources
    rows.right.sources = sources
    let made = sideCharacters(for: c.plan)
    (rows.left.characters, rows.right.characters) = (made.left, made.right)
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

  /// 見えている範囲から、差し込み行の出どころ（古い側・3 層の中間）の色付け優先行を渡す。
  func sendVisibleRemovedLines(on surface: any TextSurface) {
    guard presented != nil, let applied else { return }
    let mode = applied.mode
    let viewport = surface.viewport
    let top = surface.lineRow(of: viewport.top)
    let count = Int(viewport.visibleLines.rounded(.up))
    switch applied.plan {
    case .twoWay(let lines, _):
      guard mode == .inline, let old else { return }
      old.setVisible(
        lines: DiffRows.oldLines(from: top, runs: viewport.lines, count: count, lines))
    case .layered(let layers, _):
      if mode == .inline, let old {
        old.setVisible(
          lines: DiffRows.layeredOldLines(
            from: top, runs: viewport.lines, count: count, layers))
      }
      if let middle {
        middle.setVisible(
          lines: DiffRows.layeredIndexLines(
            from: top, runs: viewport.lines, count: count, layers, side: mode == .side))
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
    content == .ready && !pending && source.isCaughtUp && appliedIsCurrent
  }

  private func carryTop(to surface: any TextSurface) {
    guard let carried, let applied else { return }
    self.carried = nil
    guard !isListed || holdsTop() else { return }
    switch carried {
    case .anchor(let anchor):
      let row: LineRow =
        switch applied.plan {
        case .twoWay(let lines, _):
          DiffRows.lineRow(of: anchor, lines, side: applied.mode == .side)
        case .layered(let layers, _):
          DiffRows.layeredLineRow(of: anchor, layers, side: applied.mode == .side)
        }
      surface.scroll(to: surface.position(ofLineRow: row))
    case .position(let position): surface.scroll(to: position)
    case .reading(let reading): surface.scroll(to: reading)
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
    guard let first = applied?.plan.changeHunks.first else { return }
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
