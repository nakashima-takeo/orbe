import AppKit
import OrbeEditorCore

/// 縦の並びの差し込みと文書の行の見え方と表示の構成（契約）。並びを変えるのは取引の中だけで、確定するときに見えている先頭の
/// 行を画面の同じ位置に保ち（→ `keepFirstVisibleLine`）、出すときに材料へ書く。表示の構成と並びは一緒に置き、1 つの
/// 取引で確定する。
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

  /// 並びを置く（取引の中で）。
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

  /// 並びの契約を検査し、絵の差し込みの一覧を返す。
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

  /// 出どころごとの写し・折り返しメモ・バイト計を、添字ごとの一致結果（`sameSources`）に従って引き継ぐ。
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

  /// 取引の確定の最初に、畳みの添字を畳みの知らせの受け手へ渡す——選択が変わってキャレット（空の選択）が在る畳みと、本文の
  /// 区間を見せる取引で区間が掛かる畳み（取引の中で 1 度だけ。受け手が置き直した並びは同じ取引に入り、見せるスクロールは
  /// 置き直した並びで決まる）。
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

  /// 取引が見せる本文の区間（本文の場の見せ方で、区間か主のキャレット）。見せない取引と、縦の並びの中の位置か絵の差し込みの
  /// 中の範囲で頼んだ見せ方では nil。
  private var revealedRange: NSRange? {
    guard let transaction, transaction.reveal != .none, transaction.revealSite === bodySite,
      transaction.revealingRows == nil, transaction.revealingZone == nil
    else { return nil }
    return transaction.revealing
      ?? NSRange(location: editor.state.cursors.primary.position, length: 0)
  }

  /// 差し込みの列 `insertions` の塊（絵の差し込みと空きは、今の高さで）。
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

  /// 出どころの役割が変わった。生きている全出どころの写しを引き直して材料に置く（解放済みの要素は直前の写しを維持する）。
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

  /// 表示の構成を置く（取引の中で）。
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

  /// 今の並びが `rows` と同じ中身か。比べるのは 4 つ——差し込み、区間の見え方、畳み、出どころの配列。受け手
  /// （→ `retarget`）と、字の範囲（→ `setCharacters`）と、行の中へ差し込む字（→ `setInsertedCharacters`）は比べない。数・末尾の区間の始まり・差し込みの境と形（中身の種類・
  /// 差し込んだ行の数・絵の差し込みと空きの同一性・飾り帯の番号）・畳みを先に比べ、区間と差し込んだ行の中身は最後に比べる。
  /// 中身の違う並びを軽い比較で早く見分けるため、末尾の区間の始まりを先に確かめる。一致する並びは最後まで比べるので、判定は
  /// 順に依らない。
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

  /// 今の並びの `index` 番目の出どころが `source` か。
  private func holdsSource(_ source: any SurfaceRowSource, at index: Int) -> Bool {
    index < rowSources.count && rowSources[index].value === source
  }

  /// 中身が今の並びと同じ `rows` については、受け手だけを `rows` のものに付け替える。受け手は知らせるときに引くだけ
  /// なので、並びは置き直さない（別の diff が同じ並びを載せ直しても、縦の並びを作り直さない）。
  private func retarget(_ rows: SurfaceRows) {
    leadingMarkTarget = rows.leadingMarkTarget
    foldTarget = rows.foldTarget
    actionGutterTarget = rows.actionGutterTarget
    numberSelectTarget = rows.numberSelectTarget
  }

  /// 今の並びと、同じ数の差し込み `insertions` の境と形（中身の種類・差し込んだ行の数・絵の差し込みと空きの同一性・飾り帯の
  /// 番号）が同じか。差し込んだ行の中身は比べない（→ `holdsInsertedLines`）。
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

  /// 境と形が今の並びと同じ差し込み `insertions`（→ `holdsShapes`）の、差し込んだ行の中身が同じか。
  private func holdsInsertedLines(_ insertions: [RowInsertion]) -> Bool {
    let contents = rows.contents
    for i in 0..<insertions.count {
      guard case .lines(let lines) = insertions[i].content, case .lines(let laid) = contents[i]
      else { continue }
      for j in 0..<lines.count where lines[j] != laid[j] { return false }
    }
    return true
  }

  /// 並びが `before` から今の並びに変わった——`before` で見えていた先頭の所（文書の行か差し込んだ行の段。絵の差し込みか
  /// 空きの上なら、その下の差し込んだ行か文書の行）が画面の同じ位置に残るよう、縦の位置を差の分だけずらす（まだ
  /// 出していない並びの置いた位置があればそれを、無ければ箱の位置をずらす）。塊の中の行は差し込んだ行だけを数えた座標で引き当てる
  /// ——読んでいる行と次の文書の行の間の絵の差し込みの高さが変わっても、読んでいる行が動かない。文書の行と差し込んだ行の段は、
  /// 段の頭の字（行の中へ差し込んだ字なら、その差し込みの同じ字）を含む今の段で引き当てる——折り返しが変わっても、読んでいた
  /// 字が動かない（段が減っていれば最後の段）。見えて
  /// いる高さが無いか、文書の先頭（位置 0）にいれば何もしない——先頭では、文書の先頭に置いた塊をそのまま見せる。先頭の
  /// 段が、項目の高さのうち段の数を超える所（字の無い段）なら、その段の字は、相手の面
  /// （`partner`）の、同じ順番の項目に在る——相手の面の、取引の前の折り返しでその段の頭の字を引き、今の折り返しでその字を
  /// 含む段を引く（引けなければ、同じ段の番号）。
  func keepFirstVisibleLine(
    from before: RowLayout, lineCount: Int, partner: PartnerRows?, shown: StackShownCache
  ) {
    let shiftsPending = stack?.hasPendingInstantPosition == true
    let view = surfaceView(in: shown, applyingPendingPlace: shiftsPending)
    let top = view.limits.clampedY(view.position)
    guard view.limits.viewport.y > 0, top > 0 else { return }
    let dy = rowShift(at: top, from: before, lineCount: lineCount, partner: partner)
    guard dy != 0 else { return }
    if shiftsPending, let stack {
      stack.shiftPendingPosition(
        by: dy, from: self, beforeHeight: before.totalHeight(lineCount: lineCount))
    } else {
      pending.shift += dy
    }
  }

  /// 並びが `before` から今の並びに変わったとき、`before` で縦位置 `top` にあった行（段）の移動量（pt）。
  func rowShift(at top: Double, from before: RowLayout, lineCount: Int, partner: PartnerRows?)
    -> Double
  {
    let row = before.lineRow(of: before.position(atY: top, lineCount: lineCount))
    var now = rows.unit(ofLineRow: row)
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
      now = rows.unit(ofLineRow: LineRow(line: row.line, offset: row.offset, segment: segment))
    }
    return (now - before.unit(ofLineRow: row)) * rows.lineHeight
  }

  /// 相手と同じ高さの空きの高さ——相手の面に置いた絵の差し込み `zone` の絵の高さ（無ければ 0）。
  func gapHeight(_ zone: ObjectIdentifier) -> Double {
    Double(max(0, partner?.zones[zone]?.picture.height ?? 0))
  }

  /// 相手と同じ高さの空きを、相手の今の絵の高さに揃える（相手の絵の差し込みの出入りと高さの変化・相手が付いた・外れた）。
  /// 変われば取引の中で並びを組み直し、見えている先頭の行を確定で保つ。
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
