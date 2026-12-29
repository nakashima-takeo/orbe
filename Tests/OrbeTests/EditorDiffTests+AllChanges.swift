import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

extension EditorDiffTests {
  func testAllChangesTransitionsBetweenOneAndTwoStepsOnLiveEdit() throws {
    try repo.write("a.txt", "one\nSTAGED\nthree\nfour\n")
    XCTAssertTrue(repo.git(["add", "a.txt"]).isSuccess)
    let (tab, window) = tab()
    let diff = try tab.group.editor.openDiff(id("a.txt", .allChanges))
    waitRows(diff, "ステージ済みのみは 1 ステップ") { self.removedLines($0) == [1] }
    pumpMain(until: { diff.isCaughtUp }, "追いつく")
    XCTAssertNil(diff.middle, "重なりが無い間は middle を作らない")
    XCTAssertFalse(try engine(diff.newSurface).rows.hasRowBands)

    let document = try XCTUnwrap(diff.document)
    document.surface.replaceAll(with: "one\nWORKTREE\nthree\nfour\n")
    waitRows(diff, "重なり編集で 2 ステップ連結へ遷移") { $0.hasRowBands }
    XCTAssertNotNil(diff.middle, "重なりが生まれた瞬間に middle を遅延生成")
    let inlineBands = bandIDs(in: try engine(diff.newSurface).rows)
    XCTAssertEqual(
      inlineBands, [DiffStepBand.stagedCap, DiffStepBand.unstagedCap, DiffStepBand.blockEnd])
    XCTAssertEqual(
      try engine(diff.newSurface).presentation.rowBands[DiffStepBand.unstagedCap].trailing?.label
        .text,
      "編集可")

    resize(window, width: Self.sideWidth)
    pumpMain(until: { diff.oldSurface != nil }, "並列の 2 面")
    let left = try engine(diff.oldSurface)
    let right = try engine(diff.newSurface)
    XCTAssertEqual(bandIDs(in: left.rows), bandIDs(in: right.rows))
    XCTAssertEqual(
      left.presentation.rowBands[DiffStepBand.unstagedCap].trailing?.label.text, "右で編集可")
    XCTAssertNotNil(left.presentation.lineStyles[DiffStyle.stepStagedAdded].leadingBar)
    XCTAssertNil(right.presentation.lineStyles[DiffStyle.stepStagedAdded].leadingBar)

    document.surface.replaceAll(with: "one\nSTAGED\nthree\nfour\n")
    waitRows(diff, "元に戻すと 1 ステップへ復帰") { !$0.hasRowBands }
    XCTAssertFalse(left.rows.hasRowBands)
  }

  func testAllChangesHandlesAMADDUMDAndRename() throws {
    try repo.write("du.txt", "h0\nh1\n")
    XCTAssertTrue(repo.git(["add", "du.txt"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "du"]).isSuccess)

    try repo.write("am.txt", "l0\nl1\nl2\nl3\nl4\n")
    XCTAssertTrue(repo.git(["add", "am.txt"]).isSuccess)
    try repo.write("am.txt", "l0\nl1\nEDITED\nl3\nl4\n")
    try repo.write("ad.txt", "x0\nx1\nx2\n")
    XCTAssertTrue(repo.git(["add", "ad.txt"]).isSuccess)
    try FileManager.default.removeItem(at: repo.url("ad.txt"))
    XCTAssertTrue(repo.git(["rm", "-q", "du.txt"]).isSuccess)
    try repo.write("du.txt", "w0\nw1\nw2\n")
    try repo.write("a.txt", "one\nSTAGED\nthree\nfour\n")
    XCTAssertTrue(repo.git(["add", "a.txt"]).isSuccess)
    try FileManager.default.removeItem(at: repo.url("a.txt"))

    let (tab, _) = tab()
    let am = try tab.group.editor.openDiff(id("am.txt", .allChanges))
    waitRows(am, "AM の重なりが届く") { $0.hasRowBands }
    if case .layered(let layers, _)? = am.applied?.plan {
      XCTAssertEqual(layers.segments.count, 3, "純粋追加分割で .staged / .overlap / .staged")
    } else {
      XCTFail("AM は .layered")
    }

    let ad = try tab.group.editor.openDiff(id("ad.txt", .allChanges))
    waitRows(ad, "AD の 2 ステップが届く") { $0.hasRowBands }
    XCTAssertNil(ad.document)
    XCTAssertNotNil(ad.middle)
    XCTAssertEqual(
      try engine(ad.newSurface).presentation.rowBands[DiffStepBand.unstagedCap].trailing?.label
        .text,
      "読み取り専用")

    let du = try tab.group.editor.openDiff(id("du.txt", .allChanges))
    waitRows(du, "DU の 2 ステップが届く") { $0.hasRowBands }
    XCTAssertNotNil(du.document)
    XCTAssertNil(du.middle, "DU は index 不在なので middle を作らない")
    try XCTUnwrap(du.document).surface.replaceAll(with: "w0\nw1\nw2\nw3\nw4\n")
    pumpMain(
      until: { du.applied?.plan.newSide.lines == 6 }, "DU は底が無いが本文編集で並びが即追従する")

    let md = try tab.group.editor.openDiff(id("a.txt", .allChanges))
    waitRows(md, "MD の 2 ステップが届く") { $0.hasRowBands }
    XCTAssertNil(md.document)
    XCTAssertNotNil(md.middle)
    XCTAssertEqual(
      try engine(md.newSurface).presentation.rowBands[DiffStepBand.unstagedCap].trailing?.label
        .text,
      "読み取り専用")
  }

  func testAllChangesRenameAndNowhereNotice() throws {
    XCTAssertTrue(repo.git(["mv", "a.txt", "renamed.txt"]).isSuccess)
    try repo.write("renamed.txt", "one\nSTAGED\nthree\nfour\n")
    XCTAssertTrue(repo.git(["add", "renamed.txt"]).isSuccess)
    try repo.write("renamed.txt", "one\nWORK\nthree\nfour\n")
    let (tab, _) = tab()
    let pane = tab.group.view.editor

    let rm = try tab.group.editor.openDiff(id("renamed.txt", .allChanges))
    waitRows(rm, "RM の 2 ステップが届く") { $0.hasRowBands }
    XCTAssertEqual(rm.oldSource, .some("one\ntwo\nthree\nfour\n"), "古い側は元パス a.txt の HEAD 版")
    XCTAssertEqual(rm.middleSource, "one\nSTAGED\nthree\nfour\n")

    let missing = try tab.group.editor.openDiff(id("none.txt", .allChanges))
    pumpMain(until: { missing.content == .unavailable(.nowhere) }, "3 版すべて不在")
    pumpMain(until: { pane.diffNotice == .editorDiffNowhereAllChanges })
  }

  func testAllChangesRoundTripsBetweenTwoWayAndLayeredWithoutStaleState() throws {
    try repo.write("a.txt", "one\nEDIT1\nthree\nfour\n")
    let (tab, _) = tab()
    detachBodyFromChanges(tab)
    let pane = tab.group.view.editor
    let diff = try tab.group.editor.openDiff(id("a.txt", .allChanges))
    waitRows(diff, "初期は 2 層") { self.removedLines($0) == [1] }
    pumpMain(until: { diff.isCaughtUp }, "2 層で追いつく")
    XCTAssertNil(diff.middle)

    XCTAssertTrue(repo.git(["add", "a.txt"]).isSuccess)
    pumpMain(
      until: {
        if case .layered(let layers, _)? = diff.applied?.plan, diff.isCaughtUp {
          return layers.segments.count == 1 && layers.segments[0].kind == .staged
        }
        return false
      }, "ステージで 3 層の .staged へ遷移")
    XCTAssertNil(diff.middle, "重なりが無いので middle は作らない")

    try repo.write("a.txt", "one\nEDIT2\nthree\nfour\nfive\n")
    waitRows(diff, "再編集で重なり 2 ステップへ遷移") { $0.hasRowBands }
    XCTAssertNotNil(diff.middle)
    XCTAssertNotNil(diff.stagedComparisonCache, "3 層文書経路で stagedComparisonCache が充填されている")
    pumpMain(
      until: { pane.scm.lineCounts(of: diff.id) == GitLineCounts(added: 2, deleted: 1) },
      "見出し行数が HEAD ↔ 作業ツリーの実測値に一致")

    XCTAssertTrue(repo.git(["restore", "--staged", "a.txt"]).isSuccess)
    pumpMain(
      until: {
        if case .twoWay? = diff.applied?.plan, diff.isCaughtUp { return true }
        return false
      }, "ステージ解除で 2 層へ復帰")
    XCTAssertNil(diff.middle, "2 層へ戻れば middle を破棄する")
    XCTAssertNil(diff.stagedComparisonCache, "2 層へ戻れば stagedComparisonCache も解放する")
    XCTAssertFalse(try engine(diff.newSurface).rows.hasRowBands)
  }

  private func bandIDs(in layout: RowLayout) -> [Int] {
    layout.contents.compactMap { content -> Int? in
      if case .rowBand(let id) = content { return id }
      return nil
    }
  }
}
