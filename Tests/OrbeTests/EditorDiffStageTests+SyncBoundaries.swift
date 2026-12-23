import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

/// 3 層 `documentDidSwitch` の選択解除・画面外区画解放と、両側実在空ファイル ⇄ 非空 1 行遷移の
/// `appliedStageMode` 追従・部分操作・同期再入ガードの回帰テスト。
extension EditorDiffStageTests {
  /// 3 層差分で `documentDidSwitch` が走っても `setResolved(.none)` で `planChanged` が落ちず、
  /// `.loading` / `.unavailable` のまま選択バナー・画面外区画が幽霊残存しない。
  func testThreeWayDocumentSwitchClearsSelectionBannerAndReleasesOffscreenSection() throws {
    let keys = (0..<40).map {
      EditorDiff.Key(root: repo.root, path: "l\($0).txt", kind: .allChanges)
    }
    for i in 0..<40 { try repo.write("l\(i).txt", "orig \(i)\n") }
    XCTAssertTrue(repo.git(["add", "-A"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "layered forty"]).isSuccess)
    for i in 0..<40 { try repo.write("l\(i).txt", "staged \(i)\n") }
    XCTAssertTrue(repo.git(["add", "-A"]).isSuccess)
    for i in 0..<40 { try repo.write("l\(i).txt", "work \(i)\n") }

    let (list, cleanup) = try makeStandaloneWorkingTreeList(keys: keys)
    defer { cleanup() }
    let stack = try XCTUnwrap(list.stack as? MetalSurfaceStack)
    stack.viewStateDidChange(
      size: CGSize(width: 800, height: 300), scale: 2, space: FrameMaterial.defaultSpace,
      visible: false)
    list.setWatching(true)
    list.present(.inline, widths: DiffSideSplit.Widths(left: 374, right: 374))
    list.prepareToShow()
    pumpMain(
      until: {
        list.prepared[keys[1]]?.isCaughtUp == true
          && list.prepared[keys[1]]?.resolved.layeredIndex != nil
      }, "3 層 keys[1] 準備")

    let diff1 = try XCTUnwrap(list.prepared[keys[1]])
    diff1.surface(
      try XCTUnwrap(diff1.newSurface),
      didSelectNumbers: .toggle(
        .inserted(source: 1, line: 0), group: DiffStageBucket.staged.rawValue))
    stack.scroll(toSection: AnyHashable(keys[39]))
    stack.place.flush()
    pumpMain(until: { !list.stack.nearbySections.contains(AnyHashable(keys[1])) }, "keys[1] 画面外")
    XCTAssertNotNil(list.prepared[keys[1]], "前提: 選択保持で画面外生存")

    // 作業ツリー削除で 3 層 documentDidSwitch → 裏計算待ち（.loading）の時点で即時に選択解除＆画面外区画解放
    var releasedContent: EditorDiff.Content?
    list.onRelease = { diff in
      if diff === diff1 { releasedContent = diff.content }
    }
    try FileManager.default.removeItem(at: repo.url("l1.txt"))
    pumpMain(
      until: { list.lineSelection == nil && list.prepared[keys[1]] == nil },
      "3 層 documentDidSwitch で選択解除・画面外区画解放")
    XCTAssertEqual(releasedContent, .loading, "裏計算完了を待たず .loading の時点で即時解放される")
    XCTAssertNil(diff1.presented)

    try verifyThreeWayUnavailableClearsBanner()
  }

  private func verifyThreeWayUnavailableClearsBanner() throws {
    try repo.write("bin_switch.txt", "orig\n")
    XCTAssertTrue(repo.git(["add", "bin_switch.txt"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "bin switch"]).isSuccess)
    try repo.write("bin_switch.txt", "staged\n")
    XCTAssertTrue(repo.git(["add", "bin_switch.txt"]).isSuccess)
    try repo.write("bin_switch.txt", "work\n")

    let (tab, _) = makeTab(width: 900, height: 500)
    let pane = tab.group.view.editor
    let opened = try openAllChangesPane(pane, path: "bin_switch.txt")
    pumpMain(
      until: { opened.diff.isCaughtUp && opened.diff.resolved.layeredIndex != nil }, "画面内 3 層準備")
    opened.diff.surface(
      try XCTUnwrap(opened.diff.newSurface),
      didSelectNumbers: .toggle(
        .inserted(source: 1, line: 0), group: DiffStageBucket.staged.rawValue))
    XCTAssertFalse(pane.selectionBannerHost.isHidden, "前提: バナー表示中")

    try Data([0xFF, 0xFE, 0x80, 0xC0]).write(to: repo.url("bin_switch.txt"))
    pumpMain(
      until: {
        if case .unavailable = opened.diff.content { return true }
        return false
      }, "3 層非 UTF-8 置換で .unavailable へ遷移")
    XCTAssertNil(opened.list.lineSelection, "3 層 .unavailable 遷移で選択解除")
    XCTAssertTrue(pane.selectionBannerHost.isHidden, "3 層 .unavailable 遷移で幽霊バナーを残さない")
  }

  /// 両側実在の空ファイル `""` ⇄ 非空 1 行（末尾改行なし）遷移で `appliedStageMode` が追従し、
  /// 部分操作・行番号選択が正常動作し、同期再入時のスクロール補正暴発も起きない。
  func testBothPresentEmptyAndSingleLineTransitionUpdatesStageModeAndAllowsPartialOps() throws {
    try repo.write("no_nl.txt", "old")
    XCTAssertTrue(repo.git(["add", "no_nl.txt"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "no newline"]).isSuccess)
    try repo.write("no_nl.txt", "")

    let (tab, _) = makeTab(width: 900, height: 500)
    let pane = tab.group.view.editor
    pane.scm.isLive = true
    pane.scm.isShown = true
    let diff = try tab.group.editor.openDiff(key("no_nl.txt", .workingTree))
    tab.group.editor.selectScreen(.changes)
    pumpMain(until: { diff.isCaughtUp }, "空ファイル diff 準備")
    let list = try XCTUnwrap(pane.diffList)
    let surface = try XCTUnwrap(diff.newSurface as? MetalTextSurface)
    let document = try XCTUnwrap(diff.document)
    XCTAssertEqual(
      diff.applied?.stage,
      .twoWay(bucket: .unstaged, valid: .init(oldLimit: nil, newLimit: 0)))
    XCTAssertNil(surface.rows.lineSpan(ofLine: 0)?.numberSelectGroup)

    // "" → "a"（行数・ハンク範囲不変）: appliedStageMode が追従し、行選択と部分ステージが成功する
    try repo.write("no_nl.txt", "a")
    document.reconcileWithDisk()
    XCTAssertTrue(document.waitUntilCaughtUp())
    XCTAssertTrue(diff.isCaughtUp, "空→非空1行遷移後も isCaughtUp を維持")
    XCTAssertEqual(
      diff.applied?.stage,
      .twoWay(bucket: .unstaged, valid: .init(oldLimit: nil, newLimit: nil)))
    XCTAssertEqual(
      surface.rows.lineSpan(ofLine: 0)?.numberSelectGroup, DiffStageBucket.unstaged.rawValue)

    diff.surface(
      surface, didSelectNumbers: .toggle(.document(0), group: DiffStageBucket.unstaged.rawValue))
    XCTAssertEqual(list.lineSelection?.newLines, [0], "行番号クリックで即消滅せず選択できる")
    XCTAssertFalse(pane.selectionBannerHost.isHidden)
    list.performSelectedAction(.stage)
    pumpMain(
      until: {
        pane.scm.control.operations.isEmpty
          && pane.scm.changes.staged.contains { $0.path == "no_nl.txt" }
      }, "部分ステージ完了")
    XCTAssertNil(pane.scm.control.failure, "部分ステージが .contentMismatch で固着せず成功する")
    XCTAssertEqual(repo.git(["show", ":no_nl.txt"]).stdoutText, "old\na")

    try verifyReverseSingleLineToEmptyAndNumberSelectReentryGuard(tab: tab, pane: pane)
  }

  private func verifyReverseSingleLineToEmptyAndNumberSelectReentryGuard(
    tab: WorkspaceTab, pane: EditorPaneView
  ) throws {
    // 非空 1 行（"b"）→ 空ファイル（""）の逆遷移でも appliedStageMode 追従＋選択解除
    try repo.write("no_nl_rev.txt", "old")
    XCTAssertTrue(repo.git(["add", "no_nl_rev.txt"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "no newline rev"]).isSuccess)
    try repo.write("no_nl_rev.txt", "b")
    let diff = try tab.group.editor.openDiff(key("no_nl_rev.txt", .workingTree))
    pumpMain(until: { diff.isCaughtUp }, "b の作業ツリー diff 準備")
    let list = try XCTUnwrap(pane.diffList)
    let surface = try XCTUnwrap(diff.newSurface as? MetalTextSurface)
    let document = try XCTUnwrap(diff.document)
    diff.surface(
      surface, didSelectNumbers: .toggle(.document(0), group: DiffStageBucket.unstaged.rawValue))
    XCTAssertEqual(list.lineSelection?.newLines, [0])

    try repo.write("no_nl_rev.txt", "")
    document.reconcileWithDisk()
    XCTAssertTrue(document.waitUntilCaughtUp())
    XCTAssertTrue(diff.isCaughtUp, "非空1行→空遷移後も isCaughtUp を維持")
    XCTAssertEqual(
      diff.applied?.stage,
      .twoWay(bucket: .unstaged, valid: .init(oldLimit: nil, newLimit: 0)))
    XCTAssertNil(list.lineSelection)
    XCTAssertTrue(pane.selectionBannerHost.isHidden)
    XCTAssertNil(surface.rows.lineSpan(ofLine: 0)?.numberSelectGroup)

    // 行番号クリック中の同期再入で lineSelection が解除された場合、.appeared スクロール補正が暴発しない
    try repo.write("no_nl_rev.txt", "c")
    document.reconcileWithDisk()
    XCTAssertTrue(document.waitUntilCaughtUp())
    XCTAssertTrue(diff.isCaughtUp)
    diff.applied = diff.applied.map { .init(mode: $0.mode, plan: $0.plan, stage: nil) }
    diff.surface(
      surface, didSelectNumbers: .toggle(.document(0), group: DiffStageBucket.unstaged.rawValue))
    XCTAssertNil(list.lineSelection, "refreshLineSelection 中の planChanged で選択解除")
    XCTAssertNil(list.selectionScroll, "同期再入解除後に .appeared のスクロール補正が暴発しない")
    XCTAssertTrue(pane.selectionBannerHost.isHidden)
  }
}
