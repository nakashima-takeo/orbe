import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

/// 「すべての変更」（`EditorDiff.Kind.allChanges`・`EditorDiffAllChanges`・`RowPlan` 統一・3 層遷移）の結合検証。
extension EditorDiffTests {
  /// `HEAD == index` の未ステージのみファイルは既存の 2 層経路（`.twoWay`）を通り、`middle` を生成しない。
  func testAllChangesUsesTwoWayPathWhenHeadEqualsIndex() throws {
    try repo.write("a.txt", "one\nTWO\nthree\nfour\n")
    let (tab, _) = tab()
    let diff = try tab.group.editor.openDiff(id("a.txt", .allChanges), keeping: nil)
    waitRows(diff, "2 層経路で並びが届く") { self.removedLines($0) == [1] }
    pumpMain(until: { diff.isCaughtUp }, "追いつく")
    guard case .twoWay? = diff.appliedPlan else {
      return XCTFail("HEAD == index は .twoWay のまま: \(String(describing: diff.appliedPlan))")
    }
    XCTAssertNil(diff.middle, "2 層経路では middle を作らない")
    XCTAssertFalse(try engine(diff.newSurface).rows.hasRowBands)
  }

  /// ステージ済みの行を手元で編集すると 1→2 ステップ連結へ遷移し、`middle` が遅延生成される。
  /// 元に戻すと 1 ステップへ復帰し、並列表示では左右両面の帯と項目数が揃う。
  func testAllChangesTransitionsBetweenOneAndTwoStepsOnLiveEdit() throws {
    try repo.write("a.txt", "one\nSTAGED\nthree\nfour\n")
    XCTAssertTrue(repo.git(["add", "a.txt"]).isSuccess)
    let (tab, window) = tab()
    let diff = try tab.group.editor.openDiff(id("a.txt", .allChanges), keeping: nil)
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

    // 並列へ切り替えると左右で同じ帯位置・右で編集可・左バーの有無が揃う
    resize(window, width: Self.sideWidth)
    pumpMain(until: { diff.oldSurface != nil }, "並列の 2 面")
    let left = try engine(diff.oldSurface)
    let right = try engine(diff.newSurface)
    XCTAssertEqual(bandIDs(in: left.rows), bandIDs(in: right.rows))
    XCTAssertEqual(
      left.presentation.rowBands[DiffStepBand.unstagedCap].trailing?.label.text, "右で編集可")
    XCTAssertNotNil(left.presentation.lineStyles[DiffStyle.stepStagedAdded].leadingBar)
    XCTAssertNil(right.presentation.lineStyles[DiffStyle.stepStagedAdded].leadingBar)

    // ステージ済みの内容へ戻すと 1 ステップへ復帰
    document.surface.replaceAll(with: "one\nSTAGED\nthree\nfour\n")
    waitRows(diff, "元に戻すと 1 ステップへ復帰") { !$0.hasRowBands }
    XCTAssertFalse(left.rows.hasRowBands)
  }

  /// ファイル単位の重なり（`AM`・`AD`・`DU`・`MD`）が 3 層で表示され、編集可否・`middle` 生成・`DU` 編集追従が仕様どおり。
  func testAllChangesHandlesAMADDUMDAndRename() throws {
    // まず du.txt だけを HEAD へコミットする（後ろの AM・AD のステージを巻き込まない）。
    try repo.write("du.txt", "h0\nh1\n")
    XCTAssertTrue(repo.git(["add", "du.txt"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "du"]).isSuccess)

    // AM: 新規 5 行ステージ、3 行目だけ再編集 → 分割で .staged / .overlap / .staged
    try repo.write("am.txt", "l0\nl1\nl2\nl3\nl4\n")
    XCTAssertTrue(repo.git(["add", "am.txt"]).isSuccess)
    try repo.write("am.txt", "l0\nl1\nEDITED\nl3\nl4\n")
    // AD: 新規 3 行ステージ、手元削除
    try repo.write("ad.txt", "x0\nx1\nx2\n")
    XCTAssertTrue(repo.git(["add", "ad.txt"]).isSuccess)
    try FileManager.default.removeItem(at: repo.url("ad.txt"))
    // DU: 削除ステージ、手元再作成
    XCTAssertTrue(repo.git(["rm", "-q", "du.txt"]).isSuccess)
    try repo.write("du.txt", "w0\nw1\nw2\n")
    // MD: 変更ステージ、手元削除
    try repo.write("a.txt", "one\nSTAGED\nthree\nfour\n")
    XCTAssertTrue(repo.git(["add", "a.txt"]).isSuccess)
    try FileManager.default.removeItem(at: repo.url("a.txt"))

    let (tab, _) = tab()
    let am = try tab.group.editor.openDiff(id("am.txt", .allChanges), keeping: nil)
    waitRows(am, "AM の重なりが届く") { $0.hasRowBands }
    if case .layered(let segs, _)? = am.appliedPlan {
      XCTAssertEqual(segs.count, 3, "純粋追加分割で .staged / .overlap / .staged")
    } else {
      XCTFail("AM は .layered")
    }

    let ad = try tab.group.editor.openDiff(id("ad.txt", .allChanges), keeping: nil)
    waitRows(ad, "AD の 2 ステップが届く") { $0.hasRowBands }
    XCTAssertNil(ad.document)
    XCTAssertNotNil(ad.middle)
    XCTAssertEqual(
      try engine(ad.newSurface).presentation.rowBands[DiffStepBand.unstagedCap].trailing?.label
        .text,
      "読み取り専用")

    let du = try tab.group.editor.openDiff(id("du.txt", .allChanges), keeping: nil)
    waitRows(du, "DU の 2 ステップが届く") { $0.hasRowBands }
    XCTAssertNotNil(du.document)
    XCTAssertNil(du.middle, "DU は index 不在なので middle を作らない")
    try XCTUnwrap(du.document).surface.replaceAll(with: "w0\nw1\nw2\nw3\nw4\n")
    pumpMain(
      until: { du.appliedPlan?.newSide.lines == 6 }, "DU は底が無いが本文編集で並びが即追従する")

    let md = try tab.group.editor.openDiff(id("a.txt", .allChanges), keeping: nil)
    waitRows(md, "MD の 2 ステップが届く") { $0.hasRowBands }
    XCTAssertNil(md.document)
    XCTAssertNotNil(md.middle)
    XCTAssertEqual(
      try engine(md.newSurface).presentation.rowBands[DiffStepBand.unstagedCap].trailing?.label
        .text,
      "読み取り専用")
  }

  /// rename 後の編集（`RM`）は元パスの `HEAD` 版を古い側として追い、3 版とも不在のパスは専用文言になる。
  /// 見出しの文書の印は `.workingTree` と `.allChanges` で出て `.staged` では出ない。
  func testAllChangesRenameNowhereAndHeaderMark() throws {
    XCTAssertTrue(repo.git(["mv", "a.txt", "renamed.txt"]).isSuccess)
    try repo.write("renamed.txt", "one\nSTAGED\nthree\nfour\n")
    XCTAssertTrue(repo.git(["add", "renamed.txt"]).isSuccess)
    try repo.write("renamed.txt", "one\nWORK\nthree\nfour\n")
    let (tab, _) = tab()
    let pane = tab.group.view.editor

    let rm = try tab.group.editor.openDiff(id("renamed.txt", .allChanges), keeping: nil)
    waitRows(rm, "RM の 2 ステップが届く") { $0.hasRowBands }
    XCTAssertEqual(rm.oldSource, .some("one\ntwo\nthree\nfour\n"), "古い側は元パス a.txt の HEAD 版")
    XCTAssertEqual(rm.middleSource, "one\nSTAGED\nthree\nfour\n")

    let missing = try tab.group.editor.openDiff(id("none.txt", .allChanges), keeping: nil)
    pumpMain(until: { missing.content == .unavailable(.nowhere) }, "3 版すべて不在")
    pumpMain(until: { pane.diffNotice == .editorDiffNowhereAllChanges })

    let facts = DiffFileHeader.Facts.changes(nil, usesDocument: true)
    XCTAssertEqual(
      DiffFileHeader(id("renamed.txt", .workingTree), facts: facts, mark: .unsaved).mark, .unsaved)
    XCTAssertEqual(
      DiffFileHeader(id("renamed.txt", .allChanges), facts: facts, mark: .unsaved).mark, .unsaved)
    XCTAssertEqual(
      DiffFileHeader(id("renamed.txt", .staged), facts: facts, mark: .unsaved).mark, .none)
  }

  /// 2 層（未ステージのみ）→ 3 層（ステージ済み）→ 3 層（重なり）→ 2 層（ステージ解除）の往復で、
  /// `middle` の生成・破棄と `appliedPlan`・`ScmPanel.lineCounts` が破綻せず整合する。
  func testAllChangesRoundTripsBetweenTwoWayAndLayeredWithoutStaleState() throws {
    try repo.write("a.txt", "one\nEDIT1\nthree\nfour\n")
    let (tab, _) = tab()
    detachBodyFromChanges(tab)
    let pane = tab.group.view.editor
    let diff = try tab.group.editor.openDiff(id("a.txt", .allChanges), keeping: nil)
    waitRows(diff, "初期は 2 層") { self.removedLines($0) == [1] }
    pumpMain(until: { diff.isCaughtUp }, "2 層で追いつく")
    XCTAssertNil(diff.middle)

    // ステージ → 3 層（非重なり）へ遷移
    XCTAssertTrue(repo.git(["add", "a.txt"]).isSuccess)
    pumpMain(
      until: {
        if case .layered(let segs, _)? = diff.appliedPlan, diff.isCaughtUp {
          return segs.count == 1 && segs[0].kind == .staged
        }
        return false
      }, "ステージで 3 層の .staged へ遷移")
    XCTAssertNil(diff.middle, "重なりが無いので middle は作らない")

    // 手元で同じ行を再編集 → 3 層（重なり）へ遷移し、見出し行数は HEAD ↔ 作業ツリーを返す
    try repo.write("a.txt", "one\nEDIT2\nthree\nfour\nfive\n")
    waitRows(diff, "再編集で重なり 2 ステップへ遷移") { $0.hasRowBands }
    XCTAssertNotNil(diff.middle)
    pumpMain(
      until: { pane.scm.lineCounts(of: diff.id) == GitLineCounts(added: 2, deleted: 1) },
      "見出し行数が HEAD ↔ 作業ツリーの実測値に一致")

    // ステージ解除 → HEAD == index に戻り、2 層へ復帰して middle を破棄する
    XCTAssertTrue(repo.git(["restore", "--staged", "a.txt"]).isSuccess)
    pumpMain(
      until: {
        if case .twoWay? = diff.appliedPlan, diff.isCaughtUp { return true }
        return false
      }, "ステージ解除で 2 層へ復帰")
    XCTAssertNil(diff.middle, "2 層へ戻れば middle を破棄する")
    XCTAssertFalse(try engine(diff.newSurface).rows.hasRowBands)
  }

  private func bandIDs(in layout: RowLayout) -> [Int] {
    layout.contents.compactMap { content -> Int? in
      if case .band(let id) = content { return id }
      return nil
    }
  }
}
