import OrbeEditorCore
import XCTest

@testable import Orbe

/// 3 層で、対の行を 1 行にまとめるインラインの並びと、変わった字と、対の行を真横に並べる並列。壊れると、重なりの上段が作業ツリーの
/// 字を出す・下段の消えた字が HEAD の字になる・1 度目の書き換えがどこにも出ない・並列で見比べる相手の行が真横に来ない・読んで
/// いた位置が別の行へ跳ぶ。
extension DiffRowsTests {
  /// ステージ済みだけの対と未ステージだけの対は、旧番号を持つ文書の行 1 行になる。重なりは、上段が HEAD の行（旧番号だけ）、
  /// 下段が文書の行（新番号だけ）で、どちらの段にも index の行を別に出さない。
  func testLayeredPairsTakeOneRowInEachStep() {
    let sample = LayeredVersions(
      head: ["a", "let b = 1", "c", "let d = 1", "e", "let f = 1", "g"],
      index: ["a", "let b = 2", "c", "let d = 1", "e", "let f = 2", "g"],
      work: ["a", "let b = 2", "c", "let d = 2", "e", "let f = 3", "g"])
    let rows = DiffRows.layeredInline(sample.lines, new: sample.newSide)
    XCTAssertEqual(
      rows.insertions,
      [
        RowInsertion(line: 5, content: .rowBand(DiffStepBand.stagedCap)),
        RowInsertion(
          line: 5,
          content: .lines([
            InsertedLine(
              line: 5, source: 0, showsNumber: true, style: DiffStyle.stepStagedModified)
          ])),
        RowInsertion(line: 5, content: .rowBand(DiffStepBand.unstagedCap)),
        RowInsertion(line: 6, content: .rowBand(DiffStepBand.blockEnd)),
      ])
    XCTAssertEqual(
      rows.spans,
      [
        LineSpan(line: 0, otherNumber: 1),
        LineSpan(line: 1, style: DiffStyle.modified, otherNumber: 2),
        LineSpan(line: 2, otherNumber: 3),
        LineSpan(line: 3, style: DiffStyle.modified, otherNumber: 4),
        LineSpan(line: 4, otherNumber: 5),
        LineSpan(line: 5, style: DiffStyle.stepUnstagedModified),
        LineSpan(line: 6, otherNumber: 7),
      ])
    let staged = DiffRows.stagedLayeredInline(
      sample.lines, new: sample.newSide, stage: .init(mode: sample.mode, selection: nil))
    XCTAssertEqual(
      staged.rows.spans.compactMap(\.style),
      [DiffStyle.stagedModified, DiffStyle.modified, DiffStyle.stepUnstagedModified],
      "操作のある並びでは、ステージ済みだけの対はステージ済みの型になる")
    XCTAssertEqual(staged.actions.map(\.lineCount).max(), 1)
  }

  /// 乱数の版で、どの行も過不足なく並び、位置が錨を経て元に戻り、変わった字から前の版と次の版の行を組み直せる。操作のある並びも同じ行に
  /// なり、選べる行は並びの順と一致する。
  func testRandomLayeredPairsKeepRowsPositionsAndCharacters() {
    var versions = PairedVersions(seed: 0x43)
    var modified: [Int?: Int] = [:]
    for round in 0..<200 {
      let head = versions.lines(12)
      let index = versions.edited(head)
      let sample = LayeredVersions(head: head, index: index, work: versions.edited(index))
      let rows = InlineRow.all(
        DiffRows.layeredInline(sample.lines, new: sample.newSide), lines: sample.work.count)
      assertEveryLineAppearsOnce(rows, sample, "回 \(round)")
      assertPositionsRoundTrip(
        rows, "回 \(round)", anchor: { DiffRows.layeredAnchor(at: $0, sample.lines, side: false) },
        lineRow: { DiffRows.layeredLineRow(of: $0, sample.lines, side: false) })
      assertCharacters(rows, sample, "回 \(round)")
      assertStagedRows(rows, sample, "回 \(round)")
      for row in rows { modified[row.style, default: 0] += 1 }
    }
    for style in [
      DiffStyle.modified, DiffStyle.stepStagedModified, DiffStyle.stepUnstagedModified,
    ] {
      XCTAssertGreaterThan(modified[style] ?? 0, 100, "前提: まとまった行がある（型 \(style)）")
    }
  }

  func testRandomLayeredPairsFaceEachOtherSideBySideInEachStep() {
    var versions = PairedVersions(seed: 0x47)
    var paired: [Int?: Int] = [:]
    for round in 0..<100 {
      let sample = LayeredVersions(&versions)
      let (left, right) = sample.side
      XCTAssertEqual(left.count, right.count, "回 \(round)")
      for case (.band(let band), let other) in zip(left, right) {
        XCTAssertEqual(other, .band(band), "回 \(round)")
      }
      let rows = zip(left, right).filter { $0.0.row != nil }.map { [$0.text, $1.text] }
      let (head, index, work) = (sample.head, sample.index, sample.work)
      let pairs: [[String?]] =
        sample.lines.staged.pairs.map { [head[$0.old], index[$0.new]] }
        + sample.lines.unstaged.pairs.map { [index[$0.old], work[$0.new]] }
      let unchanged: [[String?]] = head.filter { index.contains($0) && work.contains($0) }.map {
        [$0, $0]
      }
      for facing in pairs + unchanged {
        XCTAssertTrue(rows.contains(facing), "回 \(round) \(facing)")
      }
      XCTAssertFalse(rows.contains([nil, nil]), "回 \(round)")
      let overlapped = sample.lines.segments.flatMap { segment -> [String] in
        if case .overlap = segment.kind { Array(index[segment.index]) } else { [] }
      }
      for items in [left, right] {
        XCTAssertEqual(
          items.filter { $0.row?.source != nil && !$0.isPad }.map(\.text), overlapped,
          "重なりの index の行は、上段の右と下段の左に、1 度ずつ並ぶ: 回 \(round)")
      }
      for (item, row) in zip(left.filter { $0.row != nil }, rows) where pairs.contains(row) {
        paired[item.row?.style, default: 0] += 1
      }
    }
    for style in [
      DiffStyle.stagedRemoved, DiffStyle.removed, DiffStyle.stepStagedRemoved,
      DiffStyle.stepUnstagedRemoved,
    ] {
      XCTAssertGreaterThan(paired[style] ?? 0, 30, "前提: 対の行がある（型 \(style)）")
    }
  }

  func testRandomLayeredPairsKeepPositionsSideBySide() {
    var versions = PairedVersions(seed: 0x48)
    for round in 0..<100 {
      let sample = LayeredVersions(&versions)
      let (left, right) = sample.side
      assertPositionsFollowTheLeftLines(
        left: left, right: right, "回 \(round)",
        anchor: { DiffRows.layeredAnchor(at: $0, sample.lines, side: true) },
        lineRow: { DiffRows.layeredLineRow(of: $0, sample.lines, side: true) })
    }
  }

  /// まとまった行に差し込む字も、その行が見えていれば先に色が付く——色を先に作る行に、消えた字の行（2 層では古い側の行）と、
  /// 重なりの上段で増えた字がある index の行が入る。
  func testTheLinesInsertedIntoVisibleRowsAreColoredFirst() {
    let version = { (value: Int) in (0..<100).map { "let line\($0) = \(value)" } }
    let sample = LayeredVersions(head: version(1), index: version(2), work: version(3))
    XCTAssertEqual(
      DiffRows.oldLines(
        from: LineRow(line: 40), runs: [40...49], count: 10, sample.lines.unstaged), [40...50])
    // 上段の 100 行のうち、40 行目から下が見えている。
    XCTAssertEqual(
      DiffRows.layeredIndexLines(
        from: LineRow(line: 0, offset: -60), runs: [], count: 10, sample.lines, side: false),
      [40...50])
  }

  /// HEAD の行は、上段の行か旧番号を持つ文書の行として、上から順に 1 度ずつ並ぶ。重なりの index の行は、上段と下段に、1 度ずつ
  /// 並ぶ（対の行は、まとまった行の中）。
  private func assertEveryLineAppearsOnce(
    _ rows: [InlineRow], _ sample: LayeredVersions, _ label: String
  ) {
    XCTAssertEqual(
      rows.compactMap { $0.source == 0 ? $0.line : $0.otherLine }, Array(sample.head.indices),
      label)
    var (upper, lower) = ([Int](), [Int]())
    for case .overlap(let staged, let unstaged) in sample.lines.segments.map(\.kind) {
      upper += staged.flatMap(\.newLines)
      lower += unstaged.flatMap(\.oldLines)
    }
    XCTAssertEqual(
      rows.compactMap { row -> Int? in
        switch row.style {
        case DiffStyle.stepStagedAdded: row.line
        case DiffStyle.stepStagedModified: sample.lines.staged.newLine(pairedWithOld: row.line)
        default: nil
        }
      }, upper, label)
    XCTAssertEqual(
      rows.compactMap { row -> Int? in
        switch row.style {
        case DiffStyle.stepUnstagedRemoved: row.line
        case DiffStyle.stepUnstagedModified: sample.lines.unstaged.oldLine(pairedWithNew: row.line)
        default: nil
        }
      }, lower, label)
  }

  private func assertCharacters(
    _ rows: [InlineRow], _ sample: LayeredVersions, _ label: String
  ) {
    let made = DiffRows.layeredInlineCharacters(sample.lines.segments, sample.pairs)
    let sources = [sample.head, sample.index]
    let origin = { (row: InsertedCharacters.Row) in sources[row.source][row.sourceLine] }
    for row in rows {
      switch row.style {
      case DiffStyle.stepStagedModified:
        guard let next = sample.lines.staged.newLine(pairedWithOld: row.line) else {
          return XCTFail("上段の対の行が無い")
        }
        XCTAssertEqual(
          RewrittenLine(
            sample.head[row.line], made.characters.spans(ofSource: 0, line: row.line),
            made.inserted.inserted(into: row.line, of: 0), source: origin),
          RewrittenLine(before: sample.head[row.line], after: sample.index[next]), label)
      case DiffStyle.modified, DiffStyle.stepUnstagedModified:
        let old = sample.lines.unstaged.oldLine(pairedWithNew: row.line)
        guard let before = row.otherLine.map({ sample.head[$0] }) ?? old.map({ sample.index[$0] })
        else { return XCTFail("対の古い側の行が無い") }
        XCTAssertEqual(
          RewrittenLine(
            sample.work[row.line], made.characters.spans(ofLine: row.line),
            made.inserted.inserted(into: row.line, of: nil), source: origin),
          RewrittenLine(before: before, after: sample.work[row.line]), label)
      default: continue
      }
    }
  }

  private func assertStagedRows(
    _ rows: [InlineRow], _ sample: LayeredVersions, _ label: String
  ) {
    let staged = InlineRow.all(
      DiffRows.stagedLayeredInline(
        sample.lines, new: sample.newSide, stage: .init(mode: sample.mode, selection: nil)
      ).rows, lines: sample.work.count)
    XCTAssertEqual(staged.map(\.position), rows.map(\.position), label)
    XCTAssertEqual(staged.map(\.source), rows.map(\.source), label)
    XCTAssertEqual(staged.map(\.line), rows.map(\.line), label)
    XCTAssertEqual(staged.map(\.otherLine), rows.map(\.otherLine), label)
    let layout = DiffStage.Layout(
      plan: .layered(sample.lines, newSide: sample.newSide), mode: sample.mode, isSide: false)
    for bucket in [DiffStageBucket.staged, .unstaged] {
      XCTAssertEqual(
        staged.filter { $0.selectGroup == bucket.rawValue }.compactMap {
          DiffStage.mapRow($0.number, group: bucket.rawValue, in: layout)?.target
        }, DiffStage.selectableRows(for: bucket, in: layout), label)
    }
  }
}

/// HEAD・index・作業ツリーの 3 つの版と、その行の対応。
private struct LayeredVersions {
  let head: [String]
  let index: [String]
  let work: [String]
  let lines: LayeredCorrespondence
  let pairs: DiffRows.LayeredPairs

  let mode = DiffStage.Mode.layered(stagedValid: .unrestricted, unstagedValid: .unrestricted)
  var newSide: DiffRows.Side { DiffRows.Side(TextRope(work.joined(separator: "\n"))) }

  var side: (left: [SideItem], right: [SideItem]) {
    let built = DiffRows.stagedLayeredSide(
      lines, old: DiffRows.Side(head), new: newSide, stage: .init(mode: mode, selection: nil))
    return (
      SideItem.all(built.left, document: head, middle: index),
      SideItem.all(built.right, document: work, middle: index)
    )
  }

  init(_ versions: inout PairedVersions) {
    let head = versions.lines(12)
    let index = versions.edited(head)
    self.init(head: head, index: index, work: versions.edited(index))
  }

  init(head: [String], index: [String], work: [String]) {
    self.head = head
    self.index = index
    self.work = work
    let staged = LineComparison(from: head, to: index)
    let unstaged = LineComparison(from: index, to: work)
    lines = LayeredCorrespondence(staged: staged, unstaged: unstaged, stagedIndexValidLimit: nil)
    pairs = DiffRows.LayeredPairs(
      staged: staged.pairs, unstaged: unstaged.pairs,
      stagedInWorktree: staged.pairs.carried(through: unstaged.hunks))
  }
}
