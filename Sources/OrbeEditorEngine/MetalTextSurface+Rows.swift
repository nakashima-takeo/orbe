import AppKit
import OrbeEditorCore

extension MetalTextSurface {
  func setPresentation(_ presentation: SurfacePresentation, rows: SurfaceRows) {
    precondition(
      (rows.insertions.isEmpty && rows.folds.isEmpty && rows.insertedCharacters.isEmpty)
        || !presentation.showsMinimap,
      "差し込みと畳みはミニマップを出していない面にだけ置く")
    precondition(
      !presentation.showsMinimap || stack?.overview != .thumbs,
      "つまみの並びに載っている面は、ミニマップを出さない構成の面")
    let placesPresentation = presentation != self.presentation
    let placesRows = !holds(rows)
    if !placesRows { retarget(rows) }
    let renewed = IndexSet(rows.sources.indices.filter { !holdsSource(rows.sources[$0], at: $0) })
    let changes = rows.insertedCharacters.changes(
      from: self.rows.insertedCharacters.characters, renewed: renewed)
    guard placesPresentation || placesRows || !changes.isEmpty else {
      return setCharacters(rows.characters)
    }
    transact {
      if placesPresentation { placePresentation(presentation, willReplaceRows: placesRows) }
      placeInsertedCharacters(
        rows.insertedCharacters, changes, sources: rows.sources.map(\.rowSourceContent.text),
        renewed: renewed)
      if placesRows { placeRows(rows) }
      rewrapInsertedCharacters(changes)
      placeCharacters(rows.characters)
    }
  }

  private func placeRows(_ rows: SurfaceRows) {
    let insertions = rows.insertions
    let lineCount = bodySite.sourceContent?.text.lineCount ?? 1
    let sourceContents = rows.sources.map(\.rowSourceContent)
    let zoneList = validateRows(
      rows, lineCount: lineCount, sourceLines: sourceContents.map(\.text.lineCount))
    transact {
      noteRowsChange()
      cancelLeadingMarkDrag()
      if leadingMarkHover != nil {
        leadingMarkHover = nil
        publishLeadingMark()
      }
      cancelNumberSelectDrag()
      if numberSelectHover != nil {
        numberSelectHover = nil
        publishNumberSelect()
      }
      hoverGutterButton(nil)
      dropFoldBandHover()
      let sameSources = rows.sources.indices.map { holdsSource(rows.sources[$0], at: $0) }
      let kept = keptInserted(placing: insertions, lineCount: lineCount, sameSources: sameSources)
      rowSources = rows.sources.map { WeakRowSource(value: $0) }
      leadingMarkTarget = rows.leadingMarkTarget
      foldTarget = rows.foldTarget
      actionGutterTarget = rows.actionGutterTarget
      numberSelectTarget = rows.numberSelectTarget
      write { $0.rowSourceContents = sourceContents }
      syncZones(zoneList)
      syncInsertedSources(
        insertions: insertions, contents: sourceContents, sameSources: sameSources,
        keepsLines: kept.lines == .whole)
      let wrapping = wrapping(continuing: self.rows.wrapping, placing: insertions, kept: kept)
      self.rows.replace(
        blocks(insertions), spans: rows.spans, folds: rows.folds, wrapping: wrapping)
      dropStaleWrapping()
      if partner != nil, self.rows.wrapping != nil {
        transaction?.unpaired.note(
          head: kept.itemHead, tail: kept.itemTail, before: kept.itemsBefore, count: kept.items)
      }
    }
  }

  private func validateRows(_ rows: SurfaceRows, lineCount: Int, sourceLines: [Int])
    -> [SurfaceZone]
  {
    do {
      return try Self.zones(
        validating: rows, lineCount: lineCount, sourceLines: sourceLines,
        rowBands: presentation.rowBands.count)
    } catch {
      preconditionFailure(error.message)
    }
  }

  private func syncInsertedSources(
    insertions: [RowInsertion], contents: [SurfaceContent], sameSources: [Bool], keepsLines: Bool
  ) {
    var next: [InsertedSource] = contents.indices.map { index in
      if sameSources[index], index < inserted.count {
        var kept = inserted[index]
        kept.content = contents[index]
        return kept
      }
      return InsertedSource(content: contents[index])
    }
    if !keepsLines {
      let bytes = Self.insertedBytes(insertions, in: contents)
      for index in next.indices { next[index].bytes = bytes[index] }
    }
    inserted = next
  }

  func settleFoldEntry() {
    guard rows.hasFolds, transaction?.foldsSettled == false, let target = foldTarget,
      let text = currentContent?.text
    else { return }
    transaction?.foldsSettled = true
    var folds = IndexSet()
    let selections = editor.state.cursors.selections
    if let before = bodySite.change?.cursors, selections != before.selections {
      for selection in selections where selection.length == 0 {
        if let index = rows.fold(containing: text.row(containing: selection.location)) {
          folds.insert(index)
        }
      }
    }
    if let range = revealedRange {
      let first = text.row(containing: range.location)
      folds.formUnion(rows.folds(overlapping: first...text.row(containing: NSMaxRange(range))))
    }
    guard !folds.isEmpty else { return }
    target.surface(self, didEnterFolds: folds)
  }

  private var revealedRange: NSRange? {
    guard let transaction, transaction.reveal != .none, transaction.revealSite === bodySite,
      transaction.revealingRows == nil, transaction.revealingZone == nil
    else { return nil }
    return transaction.revealing
      ?? NSRange(location: editor.state.cursors.primary.position, length: 0)
  }

  private func blocks(_ insertions: [RowInsertion]) -> [RowLayout.Block] {
    insertions.map { insertion in
      switch insertion.content {
      case .lines(let lines):
        RowLayout.Block(line: insertion.line, content: .lines(lines))
      case .zone(let zone):
        RowLayout.Block(
          line: insertion.line, content: .zone(ObjectIdentifier(zone)),
          height: Double(max(0, zones[ObjectIdentifier(zone)]?.picture.height ?? 0)))
      case .gap(let zone):
        RowLayout.Block(
          line: insertion.line, content: .gap(ObjectIdentifier(zone)),
          height: gapHeight(ObjectIdentifier(zone)))
      case .rowBand(let index):
        RowLayout.Block(
          line: insertion.line, content: .rowBand(index),
          height: Double(max(0, presentation.rowBands[index].height)))
      }
    }
  }

  func rowSourceRolesDidChange(_ ranges: IndexSet) {
    guard !rowSources.isEmpty else { return }
    var updated = false
    for index in rowSources.indices {
      guard let content = rowSources[index].value?.rowSourceContent else { continue }
      if index < inserted.count { inserted[index].content = content }
      updated = true
    }
    guard updated else { return }
    let contents = inserted.map(\.content)
    write { $0.rowSourceContents = contents }
  }

  private func placePresentation(_ presentation: SurfacePresentation, willReplaceRows: Bool) {
    let restyles =
      presentation.lineStyles != self.presentation.lineStyles
      || presentation.lineOverrides != self.presentation.lineOverrides
      || presentation.characterStyles != self.presentation.characterStyles
      || presentation.gapStyle != self.presentation.gapStyle
      || presentation.leadingMark?.lineColor != self.presentation.leadingMark?.lineColor
      || presentation.foldBand != self.presentation.foldBand
      || presentation.rowBands != self.presentation.rowBands
      || presentation.actionGutter != self.presentation.actionGutter
      || presentation.numberSelectHover != self.presentation.numberSelectHover
    let previousMark = self.presentation.leadingMark
    let previousBand = self.presentation.foldBand
    let previousRowBands = self.presentation.rowBands
    transact {
      self.presentation = presentation
      pointerTargets += 1
      let placing = arrangement.placing
      arrangement = SurfaceArrangement(presentation)
      arrangement.placing = placing
      let arrangement = arrangement
      write { $0.arrangement = arrangement }
      if presentation.foldBand != previousBand { placeFoldBand() }
      if !willReplaceRows, presentation.rowBands != previousRowBands { settleRowBandHeights() }
      if presentation.actionGutter == nil { hoverGutterButton(nil) }
      if restyles { appearanceDidChange() }
      if presentation.leadingMark != previousMark {
        paintLeadingMark()
        if presentation.leadingMark == nil {
          leadingMarkHover = nil
          cancelLeadingMarkDrag()
        }
        publishLeadingMark()
      }
    }
  }

  private func holds(_ rows: SurfaceRows) -> Bool {
    let spans = rows.spans
    let laidSpans = self.rows.spans
    guard holdsSources(rows.sources), spans.count == laidSpans.count,
      rows.insertions.count == self.rows.count, rows.folds.count == self.rows.foldCount,
      spans.last?.line == laidSpans.last?.line, holdsShapes(rows.insertions),
      self.rows.holdsFolds(rows.folds)
    else { return false }
    for i in 0..<spans.count where spans[i] != laidSpans[i] { return false }
    return holdsInsertedLines(rows.insertions)
  }

  private func holdsSources(_ sources: [any SurfaceRowSource]) -> Bool {
    sources.count == rowSources.count
      && sources.indices.allSatisfy { holdsSource(sources[$0], at: $0) }
  }

  private func holdsSource(_ source: any SurfaceRowSource, at index: Int) -> Bool {
    index < rowSources.count && rowSources[index].value === source
  }

  private func retarget(_ rows: SurfaceRows) {
    leadingMarkTarget = rows.leadingMarkTarget
    foldTarget = rows.foldTarget
    actionGutterTarget = rows.actionGutterTarget
    numberSelectTarget = rows.numberSelectTarget
  }

  private func holdsShapes(_ insertions: [RowInsertion]) -> Bool {
    let boundaries = rows.boundaries
    let contents = rows.contents
    for i in 0..<insertions.count {
      guard insertions[i].line == boundaries[i] else { return false }
      switch (insertions[i].content, contents[i]) {
      case (.lines(let lines), .lines(let laid)):
        guard lines.count == laid.count else { return false }
      case (.zone(let zone), .zone(let id)), (.gap(let zone), .gap(let id)):
        guard ObjectIdentifier(zone) == id else { return false }
      case (.rowBand(let a), .rowBand(let b)):
        guard a == b else { return false }
      default:
        return false
      }
    }
    return true
  }

  private func holdsInsertedLines(_ insertions: [RowInsertion]) -> Bool {
    let contents = rows.contents
    for i in 0..<insertions.count {
      guard case .lines(let lines) = insertions[i].content, case .lines(let laid) = contents[i]
      else { continue }
      for j in 0..<lines.count where lines[j] != laid[j] { return false }
    }
    return true
  }

  func keepFirstVisibleLine(
    from before: RowLayout, lineCount: Int, partner: PartnerRows?, shown: StackShownCache
  ) {
    guard let stack else { return }
    let shiftsPending = stack.hasPendingAbsolutePosition
    let view = stack.firstVisibleSurfaceView(
      of: self, in: shown, applyingPendingPlace: shiftsPending)
    let top = view.limits.clampedY(view.position)
    guard view.limits.viewport.y > 0, top > 0 else { return }
    let dy = rowShift(at: top, from: before, lineCount: lineCount, partner: partner)
    guard dy != 0 else { return }
    if shiftsPending {
      stack.shiftPendingPosition(
        by: dy, from: self, beforeHeight: before.totalHeight(lineCount: lineCount))
    } else {
      pending.shift += dy
    }
  }

  func rowShift(at top: Double, from before: RowLayout, lineCount: Int, partner: PartnerRows?)
    -> Double
  {
    let row = before.lineRow(of: before.position(atY: top, lineCount: lineCount))
    return rowShift(of: row, from: before, partner: partner).dy
  }

  func shift(
    of anchor: inout RevealedAnchor, from before: RowLayout, partner: PartnerRows?,
    visibleTopY: Double, viewportHeight: Double
  ) -> Double {
    guard case .surface(var surface) = anchor else { return 0 }
    let row: LineRow
    switch surface.target {
    case .row(let current):
      row = current
    case .position(let position):
      let beforeLineCount = pending.content?.text.lineCount ?? committedLineCount
      let previous = before.unit(of: position, lineCount: beforeLineCount)
      return (rows.unit(of: position, lineCount: currentLineCount) - previous) * rows.lineHeight
    case .zone(let id):
      guard let previous = before.block(ofZoneOrGap: id) else { return 0 }
      if let block = rows.block(ofZoneOrGap: id) {
        let beforeTop = before.top(ofBlock: previous)
        let afterTop = rows.top(ofBlock: block)
        let dy = afterTop - beforeTop
        let dh = rows.heights[block] - before.heights[previous]
        if dh < 0, visibleTopY > beforeTop {
          let shiftedTop = visibleTopY + dy
          let afterBottom = afterTop + rows.heights[block]
          if afterBottom < shiftedTop + viewportHeight {
            return max(afterTop, afterBottom - viewportHeight) - visibleTopY
          }
        }
        return dy
      }
      guard let fallback = before.lineRowAbove(block: previous) else {
        anchor = .top
        return 0
      }
      row = fallback
    }
    let (dy, next) = rowShift(of: row, from: before, partner: partner)
    surface.target = .row(next)
    anchor = .surface(surface)
    return dy
  }

  private func rowShift(of row: LineRow, from before: RowLayout, partner: PartnerRows?)
    -> (dy: Double, next: LineRow)
  {
    var next = row
    if row.segment > 0 {
      let item = LineRow(line: row.line, offset: row.offset)
      var segment = row.segment
      let wrap = before.wrap(of: item)
      if let own = RowLayout.textSegment(row.segment, in: wrap) {
        let head = before.map(of: item).target(at: wrap?.start(of: own) ?? 0)
        segment = rows.wrap(of: item)?.segment(at: rows.map(of: item).shown(of: head)) ?? 0
      } else if let partner,
        let old = partner.before.wrapAndMap(ofItem: before.itemIndex(of: item)),
        let wrap = old.wrap, row.segment < wrap.segments,
        let new = partner.now.wrapAndMap(ofItem: rows.itemIndex(of: item))
      {
        let head = old.map.target(at: wrap.start(of: row.segment))
        segment = new.wrap?.segment(at: new.map.shown(of: head)) ?? 0
      }
      next = LineRow(line: row.line, offset: row.offset, segment: segment)
    }
    return ((rows.unit(ofLineRow: next) - before.unit(ofLineRow: row)) * rows.lineHeight, next)
  }

  func gapHeight(_ zone: ObjectIdentifier) -> Double {
    Double(max(0, partner?.zones[zone]?.picture.height ?? 0))
  }

  func settleGaps() {
    guard rows.hasGaps else { return }
    var changed: [Int: Double] = [:]
    for (index, content) in rows.contents.enumerated() {
      guard case .gap(let zone) = content else { continue }
      let mirrored = gapHeight(zone)
      if mirrored != rows.heights[index] { changed[index] = mirrored }
    }
    guard !changed.isEmpty else { return }
    transact {
      noteRowsChange()
      rows.setHeights(changed)
    }
  }
}
