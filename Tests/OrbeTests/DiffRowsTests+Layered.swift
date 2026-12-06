import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

/// 3 層並び（`DiffRows.layeredInline`・`DiffRows.layeredSide`・可視行・錨・`DiffStepBand`・`DiffStyle`）の検証。
extension DiffRowsTests {
  private func layeredHunks(_ a: String?, _ b: String?) -> [LineHunk] {
    DiffRows.hunks(
      old: a.map(TextRope.init), new: b.map(TextRope.init), limit: EditorDiff.hunkLimit)
  }

  /// 3 層インライン——重なり ①〜④・複数行部分重なり・`AM`・`AD`・`DU`・`MD` で帯順・出どころ・番号有無・スタイル・文脈復帰が正しい。
  func testLayeredInlineBuildsStepBandsSourcesAndStyles() {
    let head = "k0\nlet a = 1\nk2\nlet b = 10\nk4\nk5\n"
    let index = "k0\nlet a = 2\nk2\nlet b = 20\nk4\nprint()\nk5\n"
    let work = "k0\nlet a = 3\nk2\nlet b = 10\nk4\nk5\n"
    let segments = DiffLayers.merge(
      staged: layeredHunks(head, index), unstaged: layeredHunks(index, work))
    let rows = DiffRows.layeredInline(segments, new: DiffRows.Side(TextRope(work)))

    // ① 1→2→3（境 1）、② 10→20→10（境 3）、③ なし→print→なし（境 5）の 3 ブロック
    let bands = rows.insertions.compactMap { ins -> (Int, Int)? in
      if case .band(let id) = ins.content { return (ins.line, id) }
      return nil
    }
    XCTAssertEqual(bands.map(\.0), [1, 1, 2, 3, 3, 4, 5, 5, 5])
    XCTAssertEqual(
      bands.map(\.1),
      [
        DiffStepBand.stagedCap, DiffStepBand.unstagedCap, DiffStepBand.blockEnd,
        DiffStepBand.stagedCap, DiffStepBand.unstagedCap, DiffStepBand.blockEnd,
        DiffStepBand.stagedCap, DiffStepBand.unstagedCap, DiffStepBand.blockEnd,
      ])

    // 境 1 の上段は HEAD(source:0, showsNumber:true) → index(source:1, showsNumber:false)、下段は index 削除
    let at1 = rows.insertions.filter { $0.line == 1 }
    XCTAssertEqual(at1.count, 4, "stagedCap / 上段行 / unstagedCap / 下段 index 削除")
    if case .lines(let upper) = at1[1].content {
      XCTAssertEqual(
        upper,
        [
          InsertedLine(line: 1, source: 0, showsNumber: true, style: DiffStyle.stepStagedRemoved),
          InsertedLine(line: 1, source: 1, showsNumber: false, style: DiffStyle.stepStagedAdded),
        ])
    } else {
      XCTFail("上段の差し込み行")
    }
    if case .lines(let lower) = at1[3].content {
      XCTAssertEqual(
        lower,
        [InsertedLine(line: 1, source: 1, showsNumber: false, style: DiffStyle.stepUnstagedRemoved)]
      )
    } else {
      XCTFail("下段の差し込み行")
    }

    // 文脈復帰と下段追加の span（otherNumber は下段では nil、文脈で HEAD+1 へ戻る）
    XCTAssertEqual(
      rows.spans,
      [
        LineSpan(line: 0, otherNumber: 1),
        LineSpan(line: 1, style: DiffStyle.stepUnstagedAdded),
        LineSpan(line: 2, otherNumber: 3),
        LineSpan(line: 3, style: DiffStyle.stepUnstagedAdded),
        LineSpan(line: 4, otherNumber: 5),
        LineSpan(line: 5, otherNumber: 6),
      ])
  }

  private struct LayeredCase {
    let name: String
    let head: String?
    let index: String?
    let work: String?
  }

  /// 複数行部分重なり・`AM`・`AD`・`DU`・`MD` を含む全パターンで、並列の左右の項目数・帯位置・文脈行 y が 1 対 1 一致する。
  func testLayeredSideAlignsItemsAndBandsAcrossAllOverlapPatterns() throws {
    try XCTSkipIf(RenderThread.device == nil, "Metal の装置が無い環境では面を作らない")
    let cases = [
      LayeredCase(
        name: "①〜④混在", head: "c0\na=1\nc1\nb=10\nc2\nc3\ndel\nc4\n",
        index: "c0\na=2\nc1\nb=20\nc2\nlog\nc3\nc4\n",
        work: "c0\na=3\nc1\nb=10\nc2\nc3\ndel\nc4\n"),
      LayeredCase(
        name: "複数行部分重なり", head: "h0\ns1\ns2\ns3\ns4\nh5\n",
        index: "h0\nS1\nS2\nS3\nS4\nh5\n", work: "h0\nW1\nS2\nS3\nW4\nh5\n"),
      LayeredCase(
        name: "AM", head: nil, index: "l0\nl1\nl2\nl3\nl4\n", work: "l0\nl1\nL2\nl3\nl4\n"),
      LayeredCase(name: "AD", head: nil, index: "a0\na1\na2\n", work: nil),
      LayeredCase(name: "DU", head: "d0\nd1\n", index: nil, work: "w0\nw1\nw2\nw3\n"),
      LayeredCase(
        name: "MD", head: "m0\nm1\nm2\nm3\n", index: "m0\nM1\nm2\nm3\n", work: nil),
    ]
    for sample in cases { try assertSideAligned(sample) }
  }

  private func assertSideAligned(_ sample: LayeredCase) throws {
    let staged = layeredHunks(sample.head, sample.index)
    let unstaged = layeredHunks(sample.index, sample.work)
    let segments = DiffLayers.merge(staged: staged, unstaged: unstaged)
    let oldSide = DiffRows.Side(sample.head.map(TextRope.init))
    let newSide = DiffRows.Side(sample.work.map(TextRope.init))
    var sideRows = DiffRows.layeredSide(segments, old: oldSide, new: newSide)
    let middleDoc = sample.index.map {
      RevisionDocument(
        text: $0, name: URL(fileURLWithPath: "/tmp/m.txt"),
        registry: LanguageRegistry(queriesRoot: nil))
    }
    if let middleDoc {
      sideRows.left.sources = [middleDoc]
      sideRows.right.sources = [middleDoc]
    }
    let left = try layeredSurface(
      sample.head ?? "", sideRows.left, presentation: DiffStyle.layeredSideLeft,
      bands: DiffStepBand.bands(language: .ja, mode: .side, editable: sample.work != nil),
      absent: oldSide.isAbsent)
    let right = try layeredSurface(
      sample.work ?? "", sideRows.right, presentation: DiffStyle.layeredSideRight,
      bands: DiffStepBand.plain, absent: newSide.isAbsent)
    XCTAssertEqual(
      oldSide.lines + left.rows.insertedCount, newSide.lines + right.rows.insertedCount,
      "\(sample.name): 左右の総項目数が一致")
    XCTAssertEqual(
      bandPositions(in: left.rows), bandPositions(in: right.rows),
      "\(sample.name): 左右の帯種別と y 座標が 1 対 1 一致")
    _ = middleDoc
  }

  /// 3 層の可視行（`HEAD`・`index`）と、`layeredAnchor` / `layeredLineRow` の往復一致を検証する。
  func testLayeredVisibleLinesAndAnchorRoundTrip() {
    let head = "c0\na=1\nc1\nb=10\nc2\n"
    let index = "c0\na=2\nc1\nb=20\nc2\n"
    let work = "c0\na=3\nc1\nb=10\nc2\n"
    let segments = DiffLayers.merge(
      staged: layeredHunks(head, index), unstaged: layeredHunks(index, work))

    // HEAD 行 0〜4 の往復（インライン・並列とも）
    for side in [false, true] {
      for headLine in 0..<5 {
        let row = DiffRows.layeredLineRow(
          of: DiffRows.Anchor(line: headLine, added: 0, segment: 1), segments, side: side)
        let back = DiffRows.layeredAnchor(at: row, segments, side: side)
        XCTAssertEqual(
          back, DiffRows.Anchor(line: headLine, added: 0, segment: 1),
          "side=\(side) headLine=\(headLine) の往復")
      }
    }

    // 可視 index 行は重なり区間の index 範囲だけを返す（下端の直後の境に掛かる重なりも含める）
    XCTAssertEqual(
      DiffRows.layeredIndexLines(
        from: LineRow(line: 0), runs: [0...1], count: 10, segments, side: false),
      [1...1])
    XCTAssertEqual(
      DiffRows.layeredIndexLines(
        from: LineRow(line: 0), runs: [0...2], count: 10, segments, side: false),
      [1...1, 3...3])
    XCTAssertEqual(
      DiffRows.layeredIndexLines(
        from: LineRow(line: 0), runs: [0...4], count: 10, segments, side: true),
      [1...1, 3...3])
    XCTAssertEqual(
      DiffRows.layeredOldLines(from: LineRow(line: 0), runs: [0...1], count: 10, segments),
      [0...2])
    XCTAssertEqual(
      DiffRows.layeredOldLines(from: LineRow(line: 0), runs: [0...2], count: 10, segments),
      [0...4])
  }

  /// ステップ見出しの文言・キャッシュ同一性・左右バーの有無が計画どおり。
  func testStepBandsAndLayeredStylesMatchSpecification() {
    let sideEditable = DiffStepBand.bands(language: .ja, mode: .side, editable: true)
    let sideEditable2 = DiffStepBand.bands(language: .ja, mode: .side, editable: true)
    XCTAssertEqual(sideEditable, sideEditable2, "キャッシュで同一値")
    XCTAssertEqual(sideEditable.count, 3)
    XCTAssertEqual(sideEditable[DiffStepBand.stagedCap].leading?.title.text, "ステージ済み")
    XCTAssertEqual(
      sideEditable[DiffStepBand.stagedCap].leading?.subtitle?.label.text, "HEAD → index")
    XCTAssertEqual(sideEditable[DiffStepBand.stagedCap].trailing?.label.text, "読み取り専用")
    XCTAssertEqual(sideEditable[DiffStepBand.unstagedCap].leading?.title.text, "未ステージ")
    XCTAssertEqual(
      sideEditable[DiffStepBand.unstagedCap].leading?.subtitle?.label.text, "index → 作業ツリー")
    XCTAssertEqual(sideEditable[DiffStepBand.unstagedCap].trailing?.label.text, "右で編集可")
    XCTAssertNotNil(sideEditable[DiffStepBand.unstagedCap].topLine?.dash)

    let inlineEditable = DiffStepBand.bands(language: .ja, mode: .inline, editable: true)
    XCTAssertEqual(inlineEditable[DiffStepBand.unstagedCap].trailing?.label.text, "編集可")

    let readOnly = DiffStepBand.bands(language: .ja, mode: .side, editable: false)
    XCTAssertEqual(readOnly[DiffStepBand.unstagedCap].trailing?.label.text, "読み取り専用")

    XCTAssertNotNil(DiffStyle.layeredSideLeft.lineStyles[DiffStyle.stepStagedAdded].leadingBar)
    XCTAssertNil(DiffStyle.layeredSideRight.lineStyles[DiffStyle.stepStagedAdded].leadingBar)
    XCTAssertNotNil(DiffStyle.layeredInline.lineStyles[DiffStyle.stepUnstagedAdded].leadingBar)
  }

  private struct BandPosition: Equatable {
    let band: Int
    let y: Double
  }

  private func bandPositions(in layout: RowLayout) -> [BandPosition] {
    layout.contents.enumerated().compactMap { idx, content in
      guard case .band(let id) = content else { return nil }
      return BandPosition(band: id, y: layout.top(ofBlock: idx))
    }
  }

  private func layeredSurface(
    _ text: String, _ rows: SurfaceRows, presentation: SurfacePresentation,
    bands: [RowBand], absent: Bool
  ) throws -> MetalTextSurface {
    let surface = MetalTextSurface(style: EditorStyle.make(), omittedLabel: { "+\($0)" })
    let url = try caseFile("\(UUID().uuidString).txt", text)
    let document = EditorDocument(
      url: url, contents: try EditorDocument.read(url), surface: surface,
      registry: LanguageRegistry(queriesRoot: nil))
    addTeardownBlock { _ = document }
    var pres = presentation
    pres.rowBands = bands
    pres.numbersOwnLines = !absent
    surface.setPresentation(pres, rows: rows)
    return surface
  }
}
