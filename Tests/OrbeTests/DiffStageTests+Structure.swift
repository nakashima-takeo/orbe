import AppKit
import Foundation
import OrbeEditorCore
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

/// 統合後のステージ付き 4 関数（2 層・3 層・インライン・並列）の骨格不変テストと `AM` センチネル不変条件テスト。
extension DiffStageTests {
  /// `AM` 末尾改行削除・末尾追記で `stagedIndexValidLimit` 付きマージを行うと、
  /// 全 `.staged` セグメントおよび `.overlap` 上段に操作可能な有効行・ボタン・ガター塗りが必ず備わる。
  func testAMTrailingNewlineDeleteAndAppendKeepActionableUpperStep() throws {
    for (name, work) in [("末尾改行削除", "a\nb"), ("末尾追記", "a\nb\nc\n")] {
      let indexRope = TextRope("a\nb\n")
      let workRope = TextRope(work)
      let stagedValid = DiffStage.ValidLines(old: nil, new: indexRope)
      let unstagedValid = DiffStage.ValidLines(old: indexRope, new: workRope)
      let segments = DiffLayers.merge(
        staged: DiffRows.hunks(old: nil, new: indexRope, limit: EditorDiff.hunkLimit),
        unstaged: DiffRows.hunks(old: indexRope, new: workRope, limit: EditorDiff.hunkLimit),
        stagedIndexValidLimit: stagedValid.newLimit)
      let mode = DiffStage.Mode.layered(stagedValid: stagedValid, unstagedValid: unstagedValid)
      let inlineBuilt = DiffRows.stagedLayeredInline(
        segments, new: DiffRows.Side(workRope), stage: .init(mode: mode, selection: nil))
      let sideBuilt = DiffRows.stagedLayeredSide(
        segments, old: DiffRows.Side(nil), new: DiffRows.Side(workRope),
        stage: .init(mode: mode, selection: nil))

      XCTAssertEqual(
        DiffStage.stageProgress(
          segments: segments, stagedValid: stagedValid, unstagedValid: unstagedValid),
        DiffStageProgress(staged: 2, total: 3), "\(name): 進捗は staged 2 / total 3")
      XCTAssertEqual(
        inlineBuilt.actions.filter { $0.operation == .unstage }.map(\.selection),
        [
          LinePatch.Selection(oldLines: [], newLines: [0]),
          LinePatch.Selection(oldLines: [], newLines: [1]),
        ], "\(name): 上段にも有効行 1 の解除ボタンが付く")
      XCTAssertEqual(
        sideBuilt.actions.filter { $0.operation == .unstage }.map(\.selection),
        [
          LinePatch.Selection(oldLines: [], newLines: [0]),
          LinePatch.Selection(oldLines: [], newLines: [1]),
        ], "\(name): 並列でも上段に有効行 1 の解除ボタンが付く")
      try assertAMOverlapRowAttributes(
        name: name, appended: work == "a\nb\nc\n", inlineBuilt: inlineBuilt, sideBuilt: sideBuilt)
    }
  }

  private func assertAMOverlapRowAttributes(
    name: String, appended: Bool, inlineBuilt: DiffRows.StagedInline, sideBuilt: DiffRows.StagedSide
  ) throws {
    let inlineLines = inlineBuilt.rows.insertions.flatMap { ins -> [InsertedLine] in
      if case .lines(let lines) = ins.content { return lines }
      return []
    }
    let inlineUpper = inlineLines.filter { $0.style == DiffStyle.stepStagedAdded }
    XCTAssertEqual(inlineUpper.map(\.line), [1, 2], "\(name): インライン上段は行 1＋センチネル行 2")
    XCTAssertEqual(inlineUpper[0].gutterFill, DiffActionGutter.stagedFill, "\(name): 上段有効行のガター塗り")
    XCTAssertNotNil(inlineUpper[0].gutterButtons, "\(name): 上段有効行の解除ボタン")
    XCTAssertEqual(inlineUpper[0].numberSelectGroup, 0, "\(name): 上段有効行の選択グループ")
    XCTAssertNil(inlineUpper[1].gutterFill, "\(name): 上段センチネル行にガター塗りなし")
    XCTAssertNil(inlineUpper[1].gutterButtons, "\(name): 上段センチネル行にボタンなし")
    XCTAssertNil(inlineUpper[1].numberSelectGroup, "\(name): 上段センチネル行は選択不可")

    let sideLeftLines = sideBuilt.left.insertions.flatMap { ins -> [InsertedLine] in
      if case .lines(let lines) = ins.content { return lines }
      return []
    }
    let sideRightLines = sideBuilt.right.insertions.flatMap { ins -> [InsertedLine] in
      if case .lines(let lines) = ins.content { return lines }
      return []
    }
    let upperLeftPads = sideLeftLines.filter { $0.style == DiffStyle.stepStagedPad }
    XCTAssertEqual(upperLeftPads.count, 2, "\(name): 並列上段の左詰め物は有効 1＋センチネル 1")
    XCTAssertEqual(upperLeftPads[0].gutterFill, DiffActionGutter.stagedFill)
    XCTAssertNotNil(upperLeftPads[0].gutterButtons)
    XCTAssertNil(upperLeftPads[1].gutterFill)
    XCTAssertNil(upperLeftPads[1].gutterButtons)
    let upperRight = sideRightLines.filter { $0.style == DiffStyle.stepStagedAdded }
    XCTAssertEqual(upperRight.map(\.line), [1, 2])
    XCTAssertEqual(upperRight.map(\.numberSelectGroup), [0, nil])

    if appended {
      let lowerPads = sideLeftLines.filter { $0.style == DiffStyle.stepUnstagedPad }
      XCTAssertEqual(lowerPads.count, 1, "\(name): 並列下段追記の左詰め物にボタンが付く")
      XCTAssertNotNil(lowerPads[0].gutterButtons)
      XCTAssertNil(lowerPads[0].gutterFill)
      let addedSpan = try XCTUnwrap(effectiveSpan(ofLine: 2, in: sideBuilt.right.spans))
      XCTAssertEqual(addedSpan.style, DiffStyle.stepUnstagedAdded)
      XCTAssertEqual(addedSpan.numberSelectGroup, 1)
    } else {
      let lowerRemoved = sideLeftLines.filter { $0.style == DiffStyle.stepUnstagedRemoved }
      XCTAssertEqual(lowerRemoved.map(\.line), [2], "\(name): 並列下段の末尾改行削除行")
      XCTAssertEqual(lowerRemoved[0].numberSelectGroup, 1)
      XCTAssertNotNil(lowerRemoved[0].gutterButtons)
      XCTAssertNil(lowerRemoved[0].gutterFill)
    }
  }

  /// 統合後の本番 4 関数（2 層・3 層・インライン・並列）で `otherNumber` 復帰・`folds` 透過・
  /// `.overlap` 帯順・内部文脈行の属性なし・並列左右整列 y 一致が壊れないことを検証する。
  func testStagedBuildersPreserveStructureFoldsContextAndSideAlignment() throws {
    assertTwoWayStagedStructureAndFolds()
    assertLayeredStagedOverlapContextAndFolds()
    try assertStagedLayeredSideAlignedCases()
  }

  private func assertTwoWayStagedStructureAndFolds() {
    let twoOld = TextRope((0..<12).map { "o\($0)\n" }.joined())
    var twoNewLines = (0..<12).map { "o\($0)" }
    twoNewLines[2] = "N2a"
    twoNewLines.insert("N2b", at: 3)
    let twoNew = TextRope(twoNewLines.joined(separator: "\n") + "\n")
    let twoHunks = DiffRows.hunks(old: twoOld, new: twoNew, limit: EditorDiff.hunkLimit)
    let twoFolds = DiffFolds.folds(
      twoHunks, old: DiffRows.Side(twoOld), new: DiffRows.Side(twoNew),
      opened: IndexSet(), kept: (IndexSet(), IndexSet()))
    XCTAssertFalse(twoFolds.isEmpty)
    let twoStage = DiffStage.Context(
      mode: .twoWay(bucket: .unstaged, valid: .unrestricted), selection: nil)
    let twoInline = DiffRows.stagedInline(
      twoHunks, new: DiffRows.Side(twoNew), folds: twoFolds, stage: twoStage)
    XCTAssertEqual(twoInline.rows.folds, twoFolds.map(\.new), "2 層インラインで folds が透過する")
    XCTAssertEqual(
      effectiveSpan(ofLine: 4, in: twoInline.rows.spans)?.otherNumber, 4,
      "2 層インラインで変更後の文脈行が old+1 へ復帰する")
    let twoSide = DiffRows.stagedSide(
      twoHunks, old: DiffRows.Side(twoOld), new: DiffRows.Side(twoNew), folds: twoFolds,
      stage: twoStage)
    XCTAssertEqual(twoSide.left.folds, twoFolds.map(\.old))
    XCTAssertEqual(twoSide.right.folds, twoFolds.map(\.new))
  }

  private func assertLayeredStagedOverlapContextAndFolds() {
    let layeredStage = DiffStage.Context(
      mode: .layered(stagedValid: .unrestricted, unstagedValid: .unrestricted), selection: nil)
    // 上段内部文脈行（2 つの staged ハンクが 1 つの unstaged ハンクに包含される）
    let upHead = TextRope("h0\ns1\nk2\ns3\nk4\nh5\n")
    let upIndex = TextRope("h0\nS1\nk2\nS3\nk4\nh5\n")
    let upWork = TextRope("h0\nW1\nW2\nW3\nW4\nh5\n")
    let upSegs = DiffLayers.merge(
      staged: DiffRows.hunks(old: upHead, new: upIndex, limit: EditorDiff.hunkLimit),
      unstaged: DiffRows.hunks(old: upIndex, new: upWork, limit: EditorDiff.hunkLimit))
    let upInline = DiffRows.stagedLayeredInline(
      upSegs, new: DiffRows.Side(upWork), stage: layeredStage)
    let upBands = upInline.rows.insertions.compactMap { ins -> Int? in
      if case .rowBand(let id) = ins.content { return id }
      return nil
    }
    XCTAssertEqual(
      upBands, [DiffStepBand.stagedCap, DiffStepBand.unstagedCap, DiffStepBand.blockEnd])
    let upperContext =
      upInline.rows.insertions.compactMap { ins -> [InsertedLine]? in
        if case .lines(let lines) = ins.content { return lines }
        return nil
      }.first?.filter { $0.style == DiffStyle.stepStagedContext } ?? []
    XCTAssertEqual(upperContext.map(\.line), [2, 4])
    XCTAssertTrue(
      upperContext.allSatisfy { $0.numberSelectGroup == nil && $0.gutterButtons == nil })
    XCTAssertEqual(effectiveSpan(ofLine: 5, in: upInline.rows.spans)?.otherNumber, 6)

    // 下段内部文脈行（2 つの unstaged ハンクが 1 つの staged ハンクに包含される）＋ folds 透過
    let loHead = TextRope((0..<16).map { "h\($0)\n" }.joined())
    var loIndexLines = (0..<16).map { "h\($0)" }
    for i in 1...4 { loIndexLines[i] = "S\(i)" }
    var loWorkLines = loIndexLines
    loWorkLines[1] = "W1"
    loWorkLines[4] = "W4"
    let loIndex = TextRope(loIndexLines.joined(separator: "\n") + "\n")
    let loWork = TextRope(loWorkLines.joined(separator: "\n") + "\n")
    let loSegs = DiffLayers.merge(
      staged: DiffRows.hunks(old: loHead, new: loIndex, limit: EditorDiff.hunkLimit),
      unstaged: DiffRows.hunks(old: loIndex, new: loWork, limit: EditorDiff.hunkLimit))
    let loFolds = DiffFolds.folds(
      loSegs.map { LineHunk(old: $0.head, new: $0.worktree) },
      old: DiffRows.Side(loHead), new: DiffRows.Side(loWork),
      opened: IndexSet(), kept: (IndexSet(), IndexSet()))
    XCTAssertFalse(loFolds.isEmpty)
    let loInline = DiffRows.stagedLayeredInline(
      loSegs, new: DiffRows.Side(loWork), folds: loFolds, stage: layeredStage)
    XCTAssertEqual(loInline.rows.folds, loFolds.map(\.new), "3 層インラインで folds が透過する")
    XCTAssertEqual(
      effectiveSpan(ofLine: 2, in: loInline.rows.spans)?.style, DiffStyle.stepUnstagedContext)
    XCTAssertNil(effectiveSpan(ofLine: 2, in: loInline.rows.spans)?.numberSelectGroup)
    XCTAssertNil(effectiveSpan(ofLine: 2, in: loInline.rows.spans)?.gutterButtons)
    XCTAssertEqual(effectiveSpan(ofLine: 5, in: loInline.rows.spans)?.otherNumber, 6)
    let loSide = DiffRows.stagedLayeredSide(
      loSegs, old: DiffRows.Side(loHead), new: DiffRows.Side(loWork), folds: loFolds,
      stage: layeredStage)
    XCTAssertEqual(loSide.left.folds, loFolds.map(\.old), "3 層並列左で folds が透過する")
    XCTAssertEqual(loSide.right.folds, loFolds.map(\.new), "3 層並列右で folds が透過する")
  }

  private struct SideAlignmentCase {
    let name: String
    let head: String?
    let index: String?
    let work: String?
  }

  private func assertStagedLayeredSideAlignedCases() throws {
    try XCTSkipIf(RenderThread.device == nil, "Metal の装置が無い環境では面を作らない")
    let cases = [
      SideAlignmentCase(
        name: "①〜④混在", head: "c0\na=1\nc1\nb=10\nc2\nc3\ndel\nc4\n",
        index: "c0\na=2\nc1\nb=20\nc2\nlog\nc3\nc4\n", work: "c0\na=3\nc1\nb=10\nc2\nc3\ndel\nc4\n"),
      SideAlignmentCase(
        name: "複数行部分重なり", head: "h0\ns1\ns2\ns3\ns4\nh5\n", index: "h0\nS1\nS2\nS3\nS4\nh5\n",
        work: "h0\nW1\nS2\nS3\nW4\nh5\n"),
      SideAlignmentCase(name: "AM 末尾改行削除", head: nil, index: "l0\nl1\nl2\n", work: "l0\nl1\nl2"),
      SideAlignmentCase(name: "AD", head: nil, index: "a0\na1\na2\n", work: nil),
      SideAlignmentCase(name: "DU", head: "d0\nd1\n", index: nil, work: "w0\nw1\nw2\nw3\n"),
      SideAlignmentCase(
        name: "MD", head: "m0\nm1\nm2\nm3\n", index: "m0\nM1\nm2\nm3\n", work: nil),
    ]
    for sample in cases {
      let headRope = sample.head.map(TextRope.init)
      let indexRope = sample.index.map(TextRope.init)
      let workRope = sample.work.map(TextRope.init)
      let stagedValid = DiffStage.ValidLines(old: headRope, new: indexRope)
      let unstagedValid = DiffStage.ValidLines(old: indexRope, new: workRope)
      let segments = DiffLayers.merge(
        staged: DiffRows.hunks(old: headRope, new: indexRope, limit: EditorDiff.hunkLimit),
        unstaged: DiffRows.hunks(old: indexRope, new: workRope, limit: EditorDiff.hunkLimit),
        stagedIndexValidLimit: headRope == nil ? stagedValid.newLimit : nil)
      let oldSide = DiffRows.Side(headRope)
      let newSide = DiffRows.Side(workRope)
      let built = DiffRows.stagedLayeredSide(
        segments, old: oldSide, new: newSide,
        stage: .init(
          mode: .layered(stagedValid: stagedValid, unstagedValid: unstagedValid), selection: nil))
      var leftRows = built.left
      var rightRows = built.right
      let middleDoc = sample.index.map {
        RevisionDocument(
          text: $0, name: URL(fileURLWithPath: "/tmp/m.txt"),
          registry: LanguageRegistry(queriesRoot: nil))
      }
      if let middleDoc {
        leftRows.sources = [middleDoc]
        rightRows.sources = [middleDoc]
      }
      let left = try makeStageTestSurface(
        sample.head ?? "", leftRows, presentation: DiffStyle.changesLayeredSideLeft,
        bands: DiffStepBand.bands(language: .ja, mode: .side, editable: sample.work != nil),
        absent: oldSide.isAbsent)
      let right = try makeStageTestSurface(
        sample.work ?? "", rightRows, presentation: DiffStyle.changesSideRight,
        bands: DiffStepBand.plain, absent: newSide.isAbsent)
      XCTAssertEqual(
        oldSide.lines + left.rows.insertedCount, newSide.lines + right.rows.insertedCount,
        "\(sample.name): stage != nil で左右の総項目数が一致")
      XCTAssertEqual(
        stageBandPositions(in: left.rows), stageBandPositions(in: right.rows),
        "\(sample.name): stage != nil で左右の帯種別と y 座標が 1 対 1 一致")
      _ = middleDoc
    }
  }

  private struct StageBandPosition: Equatable {
    let band: Int
    let y: Double
  }

  private func stageBandPositions(in layout: RowLayout) -> [StageBandPosition] {
    layout.contents.enumerated().compactMap { idx, content in
      guard case .rowBand(let id) = content else { return nil }
      return StageBandPosition(band: id, y: layout.top(ofBlock: idx))
    }
  }

  private func makeStageTestSurface(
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
