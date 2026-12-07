import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

/// 概要の一覧の境界条件・強調ライフサイクル・一覧での c キー・既知不具合の再現。
///
/// 壊れると何が起きるか。個別表示中に変えた確認済みが一覧へ戻ったときに反映されない・ファイル列の増減で畳みの覚えが残骸化する。
/// スレッド強調が別スレッド切替や非表示で消えない。一覧で c キーが効かない・概要テキスト選択中に c で入力欄へ打鍵できない。
/// 差分表示不可や用意済み区画への置けないスレッドジャンプで移動しない・別区画ジャンプで前の強調が残る。
extension EditorDiffListPullRequestTests {
  /// 個別表示中に確認済みを変えて「概要」へ戻ると追従する（手動開き維持）。`setFiles` で抜けた区画の覚えは破棄され、
  /// `followMarks` で畳む区画の reveal 宛先は捨てられ、個別の並びでは `followMarks` は何もしない。
  func testFollowingMarksAfterReturningFromSingleAndAcrossFileListChanges() throws {
    let pane = scene.pane
    let state = try XCTUnwrap(scene.panel.state)
    let emit = try key("src/agent/EmitBuffer.swift")
    let hooks = try key("src/agent/StateHooks.swift")
    let readme = try key("README.md")
    list.setCollapsed(false, of: emit)

    pane.headerDidPress(hooks, .path)
    let single = try XCTUnwrap(pane.diffList)
    single.followMarks { _ in true }
    XCTAssertFalse(single.isCollapsed(hooks), "個別の並びでは followMarks は何もしない")
    state.setViewed(true, paths: ["README.md"])
    pane.headerDidPress(hooks, .back)
    XCTAssertTrue(list.isCollapsed(readme), "個別中に確認済みにしたファイルは一覧へ戻ると畳まれる")
    XCTAssertFalse(list.isCollapsed(emit), "手で開き直していたファイルは開いたまま")

    // reveal 宛先の区画を followMarks で畳むと revealing が捨てられる。
    list.reveal(.thread("T_sora", comment: "C_20"), in: hooks, motion: .editorSmooth)
    XCTAssertEqual(list.revealing, hooks)
    list.followMarks { $0 == hooks }
    XCTAssertNil(list.revealing, "畳まれた reveal 宛先は破棄される")

    // setFiles で一度抜けた区画は覚えが消え、再追加後の追従で印どおりになる（残る区画の畳みは保持）。
    let original = list.files
    list.setCollapsed(true, of: hooks)
    list.setFiles(original.filter { $0 != readme })
    XCTAssertTrue(list.isCollapsed(hooks), "残る区画の畳みは保たれる")
    list.setFiles(original)
    list.followMarks { $0 == readme }
    XCTAssertTrue(list.isCollapsed(readme), "再追加された区画は初回として印に追従する")
  }

  /// 強調は別スレッドへ移ると前が消えて次が光り、利用者操作では消えず、`endReveal()` で即座に消える。
  func testHighlightSwitchesBetweenThreadsSurvivesUserInputAndClearsOnEndReveal() throws {
    let hooks = try key("src/agent/StateHooks.swift")
    list.followMarks { _ in false }
    list.reveal(
      .thread("T_sora", comment: "C_20", highlight: true), in: hooks, motion: .editorSmooth)
    let hooksDiff = { self.list.diff(of: hooks) }
    pumpMain(
      until: { hooksDiff()?.comments?.zone(thread: "T_sora")?.isHighlighted == true },
      "前提: T_sora が強調される")

    hooksDiff()?.comments?.userDidOperate()
    XCTAssertEqual(
      hooksDiff()?.comments?.zone(thread: "T_sora")?.isHighlighted, true,
      "利用者操作では強調は消えない")

    list.reveal(
      .thread("T_done_1", comment: "C_22", highlight: true), in: hooks, motion: .editorSmooth)
    pumpMain(
      until: { hooksDiff()?.comments?.zone(thread: "T_done_1")?.isHighlighted == true },
      "別スレッド T_done_1 が強調される")
    XCTAssertEqual(
      hooksDiff()?.comments?.zone(thread: "T_sora")?.isHighlighted, false,
      "前のスレッド T_sora の強調は下りる")

    list.endReveal()
    XCTAssertEqual(
      hooksDiff()?.comments?.zone(thread: "T_done_1")?.isHighlighted, false,
      "endReveal で強調が即座に下りる")
  }

  /// 概要の一覧でもキー行き先区画に c キーが効き、概要の題を選択中に c を押すとコメント欄が開いて入力欄へ打鍵できる。
  func testCommentKeyWorksInOverviewListAndReturnsPrimaryFromOverviewText() throws {
    let pane = scene.pane
    let hooks = try key("src/agent/StateHooks.swift")
    let stack = try XCTUnwrap(list.stack as? MetalSurfaceStack)
    list.followMarks { _ in false }
    pumpMain(
      until: {
        self.list.diff(of: hooks)?.content == .ready
          && self.list.diff(of: hooks)?.comments?.isSettled == true
      },
      "前提: StateHooks.swift の差分とコメント層が揃う")
    let diff = try XCTUnwrap(list.diff(of: hooks))
    let surface = try XCTUnwrap(diff.newSurface as? MetalTextSurface)
    let text = try XCTUnwrap(diff.newRevision?.text ?? diff.document?.text)
    pane.focusDiff(surface)
    surface.selectedRange = NSRange(location: text.lineStart(11), length: 0)
    XCTAssertTrue(pane.handleCommentKey(.key("c", [])), "概要の一覧でも c キーでコメント欄が開く")
    XCTAssertNotNil(diff.comments?.draft(at: .at(.new, 11)))

    // 概要の題をドラッグ選択した状態から c を押すと、主が入力欄へ戻って打鍵が届く。
    surface.selectedRange = NSRange(location: text.lineStart(12), length: 0)
    let overview = try XCTUnwrap(list.lead as? PrOverviewZone)
    stack.scrollToDocumentEdge(end: false)
    stack.place.flush()
    let entry = try XCTUnwrap(stack.drawnEntry(of: ObjectIdentifier(overview)))
    let titleLine = try XCTUnwrap(entry.hits.lines(of: "title").first)
    let view = stack.place.view
    let from = CGPoint(x: titleLine.x(of: 0) + 0.5, y: titleLine.origin.y - 3)
    let to = CGPoint(x: titleLine.x(of: 4) + 0.5, y: titleLine.origin.y - 3)
    view.mouseDown(with: NSEvent.mouse(.leftMouseDown, at: view.convert(from, to: nil), in: window))
    view.mouseDragged(
      with: NSEvent.mouse(.leftMouseDragged, at: view.convert(to, to: nil), in: window))
    view.mouseUp(with: NSEvent.mouse(.leftMouseUp, at: view.convert(to, to: nil), in: window))
    XCTAssertEqual(stack.place.primary, .stackText, "前提: 概要の題を選択している")

    XCTAssertTrue(pane.handleCommentKey(.key("c", [])), "選択中でも c キーでコメント欄が開く")
    let draft = try XCTUnwrap(diff.comments?.draft(at: .at(.new, 12)))
    view.insertText("本文入力")
    XCTAssertEqual(draft.composer.field.string, "本文入力", "主が入力欄へ戻って打鍵が届く")
  }

  /// 差分を表示できない（非 UTF-8 バイナリ）区画へなめらかスレッド reveal したとき、区画の頭へフォールバックする。
  func testSmoothRevealInAnUnavailableSectionFallsBackToTheSectionTop() throws {
    let readme = try key("README.md")
    try Data([0xFF, 0x00, 0xFE, 0x0A]).write(
      to: scene.directory.appendingPathComponent("README.md"))
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
    process.currentDirectoryURL = scene.directory
    process.arguments = ["commit", "-qam", "binary readme"]
    try process.run()
    process.waitUntilExit()
    XCTAssertEqual(process.terminationStatus, 0, "前提: バイナリをコミットできる")
    scene.panel.state?.reload()
    list.followMarks { _ in false }
    let stack = try XCTUnwrap(list.stack as? MetalSurfaceStack)
    pumpMain(
      until: { !self.list.stack.visibleSections.contains(AnyHashable(readme)) },
      "前提: README.md は画面外")

    list.reveal(.thread("T_ren", comment: "C_21"), in: readme, motion: .editorSmooth)
    pumpMain(
      until: {
        if case .unavailable? = self.list.diff(of: readme)?.content { true } else { false }
      }, "前提: README.md の差分は表示不可として確定する")
    nextTurn()
    stack.place.flush()
    XCTExpectFailure("既知の不具合: .unavailable で applyRows が早期 return し onRevealFail が呼ばれない") {
      XCTAssertTrue(
        list.stack.visibleSections.contains(AnyHashable(readme)),
        "表示できない区画でも区画の頭へフォールバックする")
    }
  }

  /// 既に用意済み（content == .ready）の区画へ置けないスレッドをなめらか reveal したとき、区画の頭へフォールバックする。
  func testSmoothRevealOfAnUnplaceableThreadInAPreparedSectionFallsBackToTheSectionTop() throws {
    let readme = try key("README.md")
    let stack = try XCTUnwrap(list.stack as? MetalSurfaceStack)
    list.followMarks { _ in false }
    list.stack.scroll(toSection: AnyHashable(readme), motion: .instant)
    stack.place.flush()
    pumpMain(
      until: {
        self.list.diff(of: readme)?.content == .ready
          && self.list.diff(of: readme)?.comments?.isSettled == true
      }, "前提: README.md を用意済みにする")
    let readmeSurface = try XCTUnwrap(list.diff(of: readme)?.newSurface)
    list.stack.keySurface = readmeSurface
    stack.scrollToDocumentEdge(end: false)
    stack.place.flush()
    XCTAssertEqual(stack.shownPosition.y, 0, accuracy: 1, "前提: 先頭へ戻っている")
    XCTAssertNotNil(list.diff(of: readme), "前提: キー行き先として用意済みのまま画面外にいる")
    XCTAssertFalse(list.stack.visibleSections.contains(AnyHashable(readme)))

    list.reveal(.thread("T_gone", comment: "C_gone"), in: readme, motion: .editorSmooth)
    nextTurn()
    stack.place.flush()
    XCTExpectFailure("既知の不具合: 用意済み区画では次回の applyRows が起きず settleRevealRequest/onRevealFail が発火しない") {
      XCTAssertTrue(
        list.stack.visibleSections.contains(AnyHashable(readme)),
        "用意済み区画の置けないスレッドでも区画の頭へフォールバックする")
    }
  }

  /// 別区画へ連続して reveal したとき、前の区画の強調と頼みは破棄され、新しい区画のスレッドだけが強調される。
  func testRevealingAnotherSectionCancelsThePreviousSectionRequestAndHighlight() throws {
    let hooks = try key("src/agent/StateHooks.swift")
    let readme = try key("README.md")
    list.followMarks { _ in false }
    list.reveal(
      .thread("T_sora", comment: "C_20", highlight: true), in: hooks, motion: .editorSmooth)
    pumpMain(
      until: { self.list.diff(of: hooks)?.comments?.zone(thread: "T_sora")?.isHighlighted == true },
      "前提: StateHooks.swift の T_sora が強調される")

    list.reveal(
      .thread("T_ren", comment: "C_21", highlight: true), in: readme, motion: .editorSmooth)
    pumpMain(
      until: { self.list.diff(of: readme)?.comments?.zone(thread: "T_ren")?.isHighlighted == true },
      "別区画 README.md の T_ren が強調される")
    XCTExpectFailure("既知の不具合: EditorDiffList.reveal が他区画の endReveal を呼ばず 2 スレッド同時強調になる") {
      XCTAssertEqual(
        list.diff(of: hooks)?.comments?.zone(thread: "T_sora")?.isHighlighted, false,
        "前の区画の強調は下りている")
    }
  }

  /// スレッド reveal 待機中に対象区画が一瞬見えて update() が走っても、comments.revealRequest が残る間は revealing を維持する。
  func testThreadRevealKeepsTheSectionWantedWhileCommentsArePending() throws {
    let hooks = try key("src/agent/StateHooks.swift")
    let stack = try XCTUnwrap(list.stack as? MetalSurfaceStack)
    list.followMarks { _ in false }
    list.stack.scroll(toSection: AnyHashable(hooks), motion: .instant)
    stack.place.flush()
    pumpMain(
      until: {
        self.list.stack.visibleSections.contains(AnyHashable(hooks))
          && self.list.diff(of: hooks)?.content == .ready
      }, "前提: StateHooks.swift が見えて用意済み")
    list.reveal(.thread("T_unsettled", comment: "C_x"), in: hooks, motion: .editorSmooth)
    XCTAssertNotNil(list.diff(of: hooks)?.comments?.revealRequest, "前提: スレッド reveal 待機中")
    list.update()
    XCTExpectFailure("既知の不具合: EditorDiffList.update が lineReveal == nil だけを見て revealing を落としてしまう") {
      XCTAssertEqual(list.revealing, hooks, "comments.revealRequest が残る間は revealing を落とさない")
    }
  }
}
