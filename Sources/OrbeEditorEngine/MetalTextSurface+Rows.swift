import AppKit
import OrbeEditorCore

/// 縦の並びの差し込みと文書の行の見え方と表示の構成（契約）。並びを変えるのは取引の中だけで、確定するときに見えている先頭の
/// 行を画面の同じ位置に保ち（→ `keepFirstVisibleLine`）、出すときに材料へ書く。表示の構成と並びは一緒に置き、1 つの
/// 取引で確定する。
extension MetalTextSurface {
  func setPresentation(_ presentation: SurfacePresentation, rows: SurfaceRows) {
    precondition(
      (rows.insertions.isEmpty && rows.folds.isEmpty) || !presentation.showsMinimap,
      "差し込みと畳みはミニマップを出していない面にだけ置く")
    precondition(
      !presentation.showsMinimap || stack?.overview != .thumbs,
      "つまみの並びに載っている面は、ミニマップを出さない構成の面")
    let placesPresentation = presentation != self.presentation
    let placesRows = !holds(rows)
    if !placesRows { retarget(rows) }
    guard placesPresentation || placesRows else { return }
    let hadInteractiveTargets = hasInteractivePointerTargets
    transact {
      if hadInteractiveTargets { transaction?.refreshesPointer = true }
      if placesPresentation { placePresentation(presentation, willReplaceRows: placesRows) }
      if placesRows { placeRows(rows) }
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
      let sameSources = rows.sources.indices.map { i in
        i < rowSources.count && rowSources[i].value != nil
          && rowSources[i].value === rows.sources[i]
      }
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
    let insertions = rows.insertions
    precondition(
      Self.boundariesAreValid(insertions, lineCount: lineCount),
      "差し込みの境は昇順で、置く時点の文書の写しの行の範囲（0...行数）に収める")
    precondition(
      Self.spansAreValid(rows.spans, lineCount: lineCount),
      "区間の始まりは重ならない昇順で、置く時点の文書の写しの行の範囲（0..<行数）に収める")
    precondition(
      Self.foldsAreValid(rows.folds, lineCount: lineCount),
      "畳みは空でなく、重ならない昇順で、置く時点の文書の写しの行の範囲（0..<行数）に収める")
    precondition(
      Self.insertedLinesAreValid(insertions, sourceLines: sourceLines),
      "差し込んだ行が指す行は、出どころの写しの行の範囲（0..<行数）に収める")
    precondition(
      Self.rowBandsAreValid(insertions, count: presentation.rowBands.count),
      "飾り帯の番号は表示の構成の rowBands の範囲に収める")
    var zoneList: [SurfaceZone] = []
    var zoneIDs = Set<ObjectIdentifier>()
    var zonesAreUnique = true
    for insertion in insertions {
      guard case .zone(let zone) = insertion.content else { continue }
      zoneList.append(zone)
      if !zoneIDs.insert(ObjectIdentifier(zone)).inserted { zonesAreUnique = false }
    }
    precondition(zonesAreUnique, "同じ絵の差し込みは並びに 1 度だけ置く")
    return zoneList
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

  /// 差し込みの境が昇順で、どれも 0...`lineCount` に収まる。
  private static func boundariesAreValid(_ insertions: [RowInsertion], lineCount: Int) -> Bool {
    var previous = Int.min
    for insertion in insertions {
      guard previous <= insertion.line, (0...lineCount).contains(insertion.line) else {
        return false
      }
      previous = insertion.line
    }
    return true
  }

  /// 区間の始まりが重複なく昇順に並び、どれも 0..<`lineCount` に収まる。
  private static func spansAreValid(_ spans: [LineSpan], lineCount: Int) -> Bool {
    var previous = Int.min
    for span in spans {
      guard previous < span.line, (0..<lineCount).contains(span.line) else { return false }
      previous = span.line
    }
    return true
  }

  /// 畳みがどれも空でなく、重ならずに昇順に並び、0..<`lineCount` に収まる。
  private static func foldsAreValid(_ folds: [Range<Int>], lineCount: Int) -> Bool {
    var previous = 0
    for fold in folds {
      guard !fold.isEmpty, fold.lowerBound >= previous, fold.upperBound <= lineCount else {
        return false
      }
      previous = fold.upperBound
    }
    return true
  }

  /// 差し込んだ行が指す行は、指すものがあれば、どれも指定の出どころの 0..<行数 に収まる。
  private static func insertedLinesAreValid(_ insertions: [RowInsertion], sourceLines: [Int])
    -> Bool
  {
    for insertion in insertions {
      guard case .lines(let lines) = insertion.content else { continue }
      for inserted in lines {
        guard let line = inserted.line else { continue }
        guard sourceLines.indices.contains(inserted.source),
          (0..<sourceLines[inserted.source]).contains(line)
        else { return false }
      }
    }
    return true
  }

  /// 飾り帯の番号がすべて 0..<`count` に収まる。
  private static func rowBandsAreValid(_ insertions: [RowInsertion], count: Int) -> Bool {
    for insertion in insertions {
      if case .rowBand(let index) = insertion.content, !(0..<count).contains(index) { return false }
    }
    return true
  }

  /// 今の並びが `rows` と同じ中身か。比べるのは 4 つ——差し込み、区間の見え方、畳み、出どころの配列。受け手は比べない
  /// （→ `retarget`）。
  private func holds(_ rows: SurfaceRows) -> Bool {
    holdsSources(rows.sources) && rows.spans == self.rows.spans
      && self.rows.holdsFolds(rows.folds) && holds(rows.insertions)
  }

  private func holdsSources(_ sources: [any SurfaceRowSource]) -> Bool {
    sources.count == rowSources.count
      && zip(sources, rowSources).allSatisfy { new, old in old.value != nil && old.value === new }
  }

  /// 中身が今の並びと同じ `rows` については、受け手だけを `rows` のものに付け替える。受け手は知らせるときに引くだけ
  /// なので、並びは置き直さない（別の diff が同じ並びを載せ直しても、縦の並びを作り直さない）。
  private func retarget(_ rows: SurfaceRows) {
    leadingMarkTarget = rows.leadingMarkTarget
    foldTarget = rows.foldTarget
    actionGutterTarget = rows.actionGutterTarget
    numberSelectTarget = rows.numberSelectTarget
  }

  /// 今の並びが `insertions` と同じ（境と中身。絵の差し込みは同一性）か。
  private func holds(_ insertions: [RowInsertion]) -> Bool {
    guard insertions.map(\.line) == rows.boundaries else { return false }
    return zip(insertions, rows.contents).allSatisfy { insertion, content in
      switch (insertion.content, content) {
      case (.lines(let lines), .lines(let laid)): lines == laid
      case (.zone(let zone), .zone(let id)), (.gap(let zone), .gap(let id)):
        ObjectIdentifier(zone) == id
      case (.rowBand(let a), .rowBand(let b)): a == b
      default: false
      }
    }
  }

  /// 並びが `before` から今の並びに変わった——`before` で見えていた先頭の所（文書の行か差し込んだ行の段。絵の差し込みか
  /// 空きの上なら、その下の差し込んだ行か文書の行）が画面の同じ位置に残るよう、縦の位置を差の分だけずらす（まだ
  /// 出していない並びの置いた位置があればそれを、無ければ箱の位置をずらす）。塊の中の行は差し込んだ行だけを数えた座標で引き当てる
  /// ——読んでいる行と次の文書の行の間の絵の差し込みの高さが変わっても、読んでいる行が動かない。文書の行と差し込んだ行の段は、
  /// 段の頭の字を含む今の段で引き当てる——折り返しが変わっても、読んでいた字が動かない（段が減っていれば最後の段）。見えて
  /// いる高さが無いか、文書の先頭（位置 0）にいれば何もしない——先頭では、文書の先頭に置いた塊をそのまま見せる。先頭の
  /// 段が、項目の高さのうち段の数を超える所（字の無い段）なら、その段の字は、相手の面
  /// （`partner`）の、同じ順番の項目に在る——相手の面の、取引の前の折り返しでその段の頭の字を引き、今の折り返しでその字を
  /// 含む段を引く（引けなければ、同じ段の番号）。
  func keepFirstVisibleLine(from before: RowLayout, lineCount: Int, partner: PartnerRows?) {
    let shiftsPending = stack?.hasPendingInstantPosition == true
    let (position, limits) = scrollState(applyingPendingPlace: shiftsPending)
    let top = limits.clampedY(position)
    guard limits.viewport.y > 0, top > 0 else { return }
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
        segment = rows.wrap(of: item)?.segment(containing: wrap?.start(of: own) ?? 0) ?? 0
      } else if let partner,
        let old = partner.before.segments(ofItem: before.itemIndex(of: item)),
        row.segment < old.count, let head = old.wrap?.start(of: row.segment),
        let new = partner.now.segments(ofItem: rows.itemIndex(of: item))
      {
        segment = new.wrap?.segment(containing: head) ?? 0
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
