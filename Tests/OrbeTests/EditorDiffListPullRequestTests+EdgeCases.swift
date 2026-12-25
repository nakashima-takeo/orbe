import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

extension EditorDiffListPullRequestTests {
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

    list.reveal(.thread("T_sora", comment: "C_20"), in: hooks, motion: .editorSmooth)
    XCTAssertEqual(list.revealing, hooks)
    list.followMarks { $0 == hooks }
    XCTAssertNil(list.revealing, "畳まれた reveal 宛先は破棄される")

    let original = list.files
    list.followMarks { $0 == readme }
    XCTAssertTrue(list.isCollapsed(readme), "前提: readme の覚えを true にする")
    list.setCollapsed(false, of: readme)
    XCTAssertFalse(list.isCollapsed(readme), "前提: 覚えが true のまま手動で開いた状態")
    list.setCollapsed(true, of: hooks)
    list.setFiles(original.filter { $0 != readme })
    XCTAssertTrue(list.isCollapsed(hooks), "残る区画の畳みは保たれる")
    list.setFiles(original)
    list.followMarks { $0 == readme }
    XCTAssertTrue(list.isCollapsed(readme), "再追加された区画は破棄後の初回として印に追従して畳まれる")
  }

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

  func testCommentKeyWorksInOverviewListAndIsDisabledWhileOverviewTextIsPrimary() throws {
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
    XCTAssertTrue(stack.isBodyPrimary, "前提: 本文が主")
    XCTAssertTrue(pane.handleCommentKey(.key("c", [])), "概要の一覧でも本文が主なら c キーでコメント欄が開く")
    XCTAssertNotNil(diff.comments?.draft(at: .at(.new, 11)))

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
    XCTAssertFalse(stack.isBodyPrimary, "並びの絵の文が主の間は本文が主でない")

    XCTAssertFalse(pane.handleCommentKey(.key("c", [])), "概要テキスト選択中は c キーを受け付けない")
    XCTAssertNil(diff.comments?.draft(at: .at(.new, 12)))

    view.keyDown(with: .key("\u{1b}", []))
    XCTAssertEqual(stack.place.primary, .keySurface, "Esc で主が本文側へ戻る")
    XCTAssertTrue(stack.isBodyPrimary)
    XCTAssertTrue(pane.handleCommentKey(.key("c", [])), "主が本文へ戻ると c キーでコメント欄が開く")
    let draft = try XCTUnwrap(diff.comments?.draft(at: .at(.new, 12)))
    view.insertText("本文入力")
    XCTAssertEqual(draft.composer.field.string, "本文入力", "入力欄へ打鍵が届く")
  }

  func testSmoothRevealInAnUnavailableSectionFallsBackToTheSectionTop() throws {
    let readme = try key("README.md")
    let state = try XCTUnwrap(scene.panel.state)
    try Data([0xFF, 0x00, 0xFE, 0x0A]).write(
      to: scene.directory.appendingPathComponent("README.md"))
    try FixtureGit(directory: scene.directory)(["commit", "-qam", "binary readme"])
    let headOutput = GitRunner.shared.runSync(["rev-parse", "HEAD"], cwd: scene.directory.path)
    XCTAssertTrue(headOutput.isSuccess, "前提: 新しい HEAD を取得できる")
    let binaryHead = try XCTUnwrap(String(bytes: headOutput.stdout, encoding: .utf8))
      .trimmingCharacters(in: .whitespacesAndNewlines)
    state.reload()
    pumpMain(
      until: { state.diffEnds?.head == binaryHead }, "前提: バイナリコミットへ両端が進む")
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
    pumpMain(
      until: {
        stack.place.flush()
        return self.list.stack.visibleSections.contains(AnyHashable(readme))
      }, "未用意の表示できない区画でも区画の頭へフォールバックする")

    let readmeIndex = try XCTUnwrap(stack.index(of: AnyHashable(readme)))
    let readmeTop = stack.geometry.top(readmeIndex)
    let backY = max(0, readmeTop - Double(stack.view.bounds.height) - 20)
    stack.placePosition(SIMD2(0, backY))
    stack.place.flush()
    XCTAssertFalse(
      list.stack.visibleSections.contains(AnyHashable(readme)), "前提: 画面外へ戻っている")
    if case .unavailable? = list.diff(of: readme)?.content {
    } else {
      XCTFail("前提: README.md が用意済み .unavailable のまま残っている")
    }
    list.reveal(.thread("T_ren", comment: "C_21"), in: readme, motion: .editorSmooth)
    pumpMain(
      until: {
        stack.place.flush()
        return self.list.stack.visibleSections.contains(AnyHashable(readme))
      }, "用意済み .unavailable の再 reveal でも区画の頭へフォールバックする")
  }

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
    pumpMain(
      until: {
        stack.place.flush()
        return self.list.stack.visibleSections.contains(AnyHashable(readme))
      }, "用意済み区画の置けないスレッドでも区画の頭へフォールバックする")
  }

  func testRevealingAnotherSectionCancelsThePreviousSectionRequestAndHighlight() throws {
    let hooks = try key("src/agent/StateHooks.swift")
    let readme = try key("README.md")
    list.followMarks { _ in false }
    list.setCollapsed(true, of: readme)
    XCTAssertNil(list.diff(of: readme), "前提: 畳んだ README.md は未用意")

    list.reveal(
      .thread("T_ren", comment: "C_21", highlight: true), in: readme, motion: .editorSmooth)
    let pendingReadme = try XCTUnwrap(list.diff(of: readme))
    XCTAssertTrue(pendingReadme.hasPendingReveal, "前提: 最初の区画に未完了の頼みがある")
    list.reveal(
      .thread("T_sora", comment: "C_20", highlight: true), in: hooks, motion: .editorSmooth)
    XCTAssertFalse(pendingReadme.hasPendingReveal, "別区画への連続 reveal で未完了の頼みが即座に破棄される")
    pumpMain(
      until: { self.list.diff(of: hooks)?.comments?.zone(thread: "T_sora")?.isHighlighted == true },
      "前提: StateHooks.swift の T_sora が強調される")

    list.reveal(
      .thread("T_ren", comment: "C_21", highlight: true), in: readme, motion: .editorSmooth)
    pumpMain(
      until: { self.list.diff(of: readme)?.comments?.zone(thread: "T_ren")?.isHighlighted == true },
      "別区画 README.md の T_ren が強調される")
    XCTAssertEqual(
      list.diff(of: hooks)?.comments?.zone(thread: "T_sora")?.isHighlighted, false,
      "前の区画の強調は下りている")
  }

  func testThreadRevealKeepsTheSectionWantedWhileCommentsArePending() throws {
    let readme = try key("README.md")
    let stack = try XCTUnwrap(list.stack as? MetalSurfaceStack)
    list.setCollapsed(true, of: readme)
    XCTAssertNil(list.diff(of: readme), "前提: 畳んだ README.md は手放されている")
    list.stack.scroll(toSection: AnyHashable(readme), motion: .instant)
    stack.place.flush()
    XCTAssertTrue(list.stack.visibleSections.contains(AnyHashable(readme)), "前提: README.md が見えている")
    list.reveal(.thread("T_ren", comment: "C_21"), in: readme, motion: .editorSmooth)
    XCTAssertEqual(list.diff(of: readme)?.content, .loading, "前提: 差分は読み込み中")
    XCTAssertNotNil(list.diff(of: readme)?.comments?.revealRequest, "前提: スレッド reveal 待機中")
    list.update()
    XCTAssertEqual(list.revealing, readme, "comments.revealRequest が残る間は revealing を落とさない")
  }

  func testHighlightLowersImmediatelyWhenPullRequestIsNoLongerOpen() throws {
    let env = try makeTwoPullRequestHost()
    defer { env.cleanup() }
    let pane = env.pane
    let thread = GitHubPullRequestReview.Thread(
      id: "T_close", path: "first.swift", lines: .at(.new, 1), isResolved: false, canReply: true,
      canResolve: true, canUnresolve: false,
      comments: [
        .init(
          id: "C_close", author: "sora", body: "確認依頼", createdAt: Date(timeIntervalSince1970: 0),
          isPending: false)
      ])
    env.gitHub1.review = .success(
      GitHubPullRequestReview(
        viewerIsAuthor: false, headCommit: env.head, pendingReview: nil, threads: [thread]))
    env.tab.group.editor.selectScreen(.pullRequest)
    pane.layoutSubtreeIfNeeded()
    pumpMain(
      until: { pane.pullRequest.state?.content?.number == 1 && pane.diffList != nil },
      "前提: PR #1 の概要一覧が出る")
    let held = try XCTUnwrap(pane.diffList)
    let firstKey = try XCTUnwrap(held.files.first { $0.path == "first.swift" })
    held.reveal(
      .thread("T_close", comment: "C_close", highlight: true), in: firstKey, motion: .editorSmooth)
    pumpMain(
      until: {
        let comments = held.diff(of: firstKey)?.comments
        return comments?.zone(thread: "T_close")?.isHighlighted == true
          && comments?.revealRequest == nil
      }, "前提: スレッドが強調され revealRequest 自体は完了している")

    let state = try XCTUnwrap(pane.pullRequest.state)
    env.gitHub1.content = .success(env.makeContentWithState(1, ["first.swift"], .closed))
    state.reload()
    pumpMain(
      until: { state.content?.state == .closed }, "前提: PR の中身が closed として読み直される")
    XCTAssertEqual(
      held.diff(of: firstKey)?.comments?.zone(thread: "T_close")?.isHighlighted, false,
      "PR が open でなくなったら 2 秒タイマー満了を待たずに即座に強調が下りる")
  }
}
