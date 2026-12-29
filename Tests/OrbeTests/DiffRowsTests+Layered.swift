import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

extension DiffRowsTests {
  private func layeredHunks(_ a: String?, _ b: String?) -> [LineHunk] {
    DiffRows.hunks(
      old: a.map(TextRope.init), new: b.map(TextRope.init), limit: LineDiff.diff)
  }

  func testLayeredInlineBuildsStepBandsSourcesAndStyles() {
    let head = "k0\nlet a = 1\nk2\nlet b = 10\nk4\nk5\n"
    let index = "k0\nlet a = 2\nk2\nlet b = 20\nk4\nprint()\nk5\n"
    let work = "k0\nlet a = 3\nk2\nlet b = 10\nk4\nk5\n"
    let segments = DiffLayers.merge(
      staged: layeredHunks(head, index), unstaged: layeredHunks(index, work))
    let rows = DiffRows.layeredInline(segments, new: DiffRows.Side(TextRope(work)))

    let bands = rows.insertions.compactMap { ins -> (Int, Int)? in
      if case .rowBand(let id) = ins.content { return (ins.line, id) }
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

    XCTAssertEqual(
      rows.spans,
      [
        LineSpan(line: 0, otherNumber: 1),
        LineSpan(line: 1, style: DiffStyle.stepUnstagedAdded),
        LineSpan(line: 2, otherNumber: 3),
        LineSpan(line: 3, style: DiffStyle.stepUnstagedAdded),
        LineSpan(line: 4, otherNumber: 5),
      ])
  }

  private struct LayeredCase {
    let name: String
    let head: String?
    let index: String?
    let work: String?
  }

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

  func testLayeredVisibleLinesAndAnchorRoundTrip() {
    let head = "c0\na=1\nc1\nb=10\nc2\n"
    let index = "c0\na=2\nc1\nb=20\nc2\n"
    let work = "c0\na=3\nc1\nb=10\nc2\n"
    let segments = DiffLayers.merge(
      staged: layeredHunks(head, index), unstaged: layeredHunks(index, work))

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

  func testLayeredInlineCoversMultiLineContextDUADAndFolds() {
    let head = "h0\ns1\ns2\ns3\ns4\nh5\n"
    let index = "h0\nS1\nS2\nS3\nS4\nh5\n"
    let work = "h0\nW1\nS2\nS3\nW4\nh5\n"
    let partialSegs = DiffLayers.merge(
      staged: layeredHunks(head, index), unstaged: layeredHunks(index, work))
    let partialRows = DiffRows.layeredInline(partialSegs, new: DiffRows.Side(TextRope(work)))
    XCTAssertEqual(
      partialRows.spans,
      [
        LineSpan(line: 0, otherNumber: 1),
        LineSpan(line: 1, style: DiffStyle.stepUnstagedAdded),
        LineSpan(line: 2, style: DiffStyle.stepUnstagedContext),
        LineSpan(line: 4, style: DiffStyle.stepUnstagedAdded),
        LineSpan(line: 5, otherNumber: 6),
      ], "下段の隙間は stepUnstagedContext・otherNumber なし、ブロック直後で HEAD+1 へ復帰")

    let duSegs = DiffLayers.merge(
      staged: layeredHunks("d0\nd1\n", nil), unstaged: layeredHunks(nil, "w0\nw1\n"))
    let duRows = DiffRows.layeredInline(duSegs, new: DiffRows.Side(TextRope("w0\nw1\n")))
    let duLines = duRows.insertions.compactMap { ins -> [InsertedLine]? in
      if case .lines(let lines) = ins.content { return lines }
      return nil
    }
    XCTAssertEqual(duLines.count, 1, "DU は上段の HEAD 削除行ブロックのみ")
    XCTAssertTrue(duLines[0].allSatisfy { $0.source == 0 && $0.showsNumber })

    assertUpperStepContextInline()
    assertADInline()

    let base = (0..<40).map { "line\($0)" }
    var idx = base
    idx[10] = "STAGED10"
    idx.insert("TEMP25", at: 25)
    let hText = base.joined(separator: "\n") + "\n"
    let iText = idx.joined(separator: "\n") + "\n"
    let foldSegs = DiffLayers.merge(
      staged: layeredHunks(hText, iText), unstaged: layeredHunks(iText, hText))
    let changeHunks = foldSegs.map { LineHunk(old: $0.head, new: $0.worktree) }
    let side = DiffRows.Side(TextRope(hText))
    let folds = DiffFolds.folds(
      changeHunks, old: side, new: side, opened: IndexSet(), kept: (IndexSet(), IndexSet()))
    let foldedRows = DiffRows.layeredInline(foldSegs, new: side, folds: folds)
    XCTAssertEqual(foldedRows.folds.count, 3, "先頭・中間・末尾の 3 区間が畳まれる")
    XCTAssertEqual(foldedRows.folds[0], 0..<7, "変更 10 の前 3 行（7..9）は残る")
    XCTAssertEqual(foldedRows.folds[1], 14..<22, "変更 10 の後 3 行と境 25 の前 3 行は残る")
  }

  private func assertUpperStepContextInline() {
    let head = "h0\ns1\nk2\ns3\nk4\nh5\n"
    let index = "h0\nS1\nk2\nS3\nk4\nh5\n"
    let work = "h0\nW1\nW2\nW3\nW4\nh5\n"
    let segs = DiffLayers.merge(
      staged: layeredHunks(head, index), unstaged: layeredHunks(index, work))
    let rows = DiffRows.layeredInline(segs, new: DiffRows.Side(TextRope(work)))
    let at1 = rows.insertions.filter { $0.line == 1 }
    XCTAssertEqual(at1.count, 4, "stagedCap / 上段行 / unstagedCap / 下段 index 削除")
    if case .lines(let stagedLines) = at1[1].content {
      XCTAssertEqual(
        stagedLines,
        [
          InsertedLine(line: 1, source: 0, showsNumber: true, style: DiffStyle.stepStagedRemoved),
          InsertedLine(line: 1, source: 1, showsNumber: false, style: DiffStyle.stepStagedAdded),
          InsertedLine(line: 2, source: 0, showsNumber: true, style: DiffStyle.stepStagedContext),
          InsertedLine(line: 3, source: 0, showsNumber: true, style: DiffStyle.stepStagedRemoved),
          InsertedLine(line: 3, source: 1, showsNumber: false, style: DiffStyle.stepStagedAdded),
          InsertedLine(line: 4, source: 0, showsNumber: true, style: DiffStyle.stepStagedContext),
        ], "上段のハンク間と末尾の未変更 HEAD 行が stepStagedContext・番号ありで並ぶ")
    } else {
      XCTFail("上段の差し込み行")
    }
  }

  private func assertADInline() {
    let segs = DiffLayers.merge(
      staged: layeredHunks(nil, "a0\na1\n"), unstaged: layeredHunks("a0\na1\n", nil))
    let rows = DiffRows.layeredInline(segs, new: DiffRows.Side(nil))
    XCTAssertEqual(rows.spans, [], "AD は作業ツリー不在なので span なし")
    let added = (0..<3).map {
      InsertedLine(line: $0, source: 1, showsNumber: false, style: DiffStyle.stepStagedAdded)
    }
    let removed = (0..<3).map {
      InsertedLine(line: $0, source: 1, showsNumber: false, style: DiffStyle.stepUnstagedRemoved)
    }
    XCTAssertEqual(
      rows.insertions,
      [
        RowInsertion(line: 0, content: .rowBand(DiffStepBand.stagedCap)),
        RowInsertion(line: 0, content: .lines(added)),
        RowInsertion(line: 0, content: .rowBand(DiffStepBand.unstagedCap)),
        RowInsertion(line: 0, content: .lines(removed)),
        RowInsertion(line: 0, content: .rowBand(DiffStepBand.blockEnd)),
      ], "AD は上段に index 追加・下段に index 削除（source: 1, showsNumber: false）が並ぶ")
  }

  func testLayeredSideWithPartnerAndWrappingAlignsBandsAndContext() throws {
    try XCTSkipIf(RenderThread.device == nil, "Metal の装置が無い環境では面を作らない")
    let long = (0..<30).map { "token\($0)" }.joined(separator: " ")
    let head = "ctx0\n\(long)\ns2\nctx_after\n"
    let index = "ctx0\nMID_SHORT\n\(long)\nctx_after\n"
    let work = "ctx0\nWORK_SHORT\n\(long)\nctx_after\n"
    let segments = DiffLayers.merge(
      staged: layeredHunks(head, index), unstaged: layeredHunks(index, work))
    let oldSide = DiffRows.Side(TextRope(head))
    let newSide = DiffRows.Side(TextRope(work))
    var sideRows = DiffRows.layeredSide(segments, old: oldSide, new: newSide)
    let middle = RevisionDocument(
      text: index, name: URL(fileURLWithPath: "/tmp/wrap.txt"),
      registry: LanguageRegistry(queriesRoot: nil))
    sideRows.left.sources = [middle]
    sideRows.right.sources = [middle]

    let narrow = CGSize(width: 220, height: 400)
    let left = try layeredSurface(
      head, sideRows.left, presentation: DiffStyle.layeredSideLeft,
      bands: DiffStepBand.bands(language: .ja, mode: .side, editable: true), absent: false)
    let right = try layeredSurface(
      work, sideRows.right, presentation: DiffStyle.layeredSideRight,
      bands: DiffStepBand.plain, absent: false)
    let stack = MetalSurfaceStack(
      style: EditorStyle.make(), overview: .thumbs, pasteboard: AppPasteboard.current)
    stack.viewStateDidChange(
      size: CGSize(width: narrow.width * 2 + 1, height: narrow.height), scale: 2,
      space: FrameMaterial.defaultSpace, visible: false)
    stack.setSections(
      [StackSection(id: "w", body: .pair(left: left, right: right))],
      layout: StackLayout(leftWidth: narrow.width))
    stack.place.flush()

    XCTAssertGreaterThan(
      left.rows.height(ofLine: 1), 1, "前提: 狭幅で長い行が実際に折り返している")
    XCTAssertEqual(bandPositions(in: left.rows), bandPositions(in: right.rows), "折り返し後も帯 y 一致")
    XCTAssertEqual(
      left.rows.y(ofLine: 3), right.rows.y(ofLine: 3), accuracy: 0.001,
      "重なりブロック後の文脈行 y が左右で一致")
    _ = middle
  }

  private struct BandPosition: Equatable {
    let band: Int
    let y: Double
  }

  private func bandPositions(in layout: RowLayout) -> [BandPosition] {
    layout.contents.enumerated().compactMap { idx, content in
      guard case .rowBand(let id) = content else { return nil }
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
