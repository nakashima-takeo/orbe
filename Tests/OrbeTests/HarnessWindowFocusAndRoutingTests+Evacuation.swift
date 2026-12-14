import AppKit
import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// テキスト選択中の未登録内部ビュー（`.other`）が `firstResponder` の状態からの
/// 全退避経路（ライブ／非ライブのセッション切替、問い合わせ全解消、問い合わせ交代・`!isOtherInputAvailable`、
/// 非ライブ／状態パネル遷移）で同期退避され `ownsKeyRouting` が維持されることを守る。
extension HarnessWindowFocusAndRoutingTests {
  /// ライブ中のテキスト選択相当 `.other` 焦点からのセッション切替・問い合わせ交代／
  /// `!isOtherInputAvailable`・問い合わせ全解消のすべてで同期退避と `ownsKeyRouting` 維持を検証する。
  func testOtherFocusEvacuatesOnLiveSessionSwitchAndInquiryTransitions() throws {
    let env = try makeLiveHarnessWindow(withWorkerRole: true)
    let (wc, window, _, body, stream, hub) = (
      env.wc, env.window, env.tab, env.body, env.stream, env.hub
    )
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }
    let otherView = makeUnregisteredOtherView(in: body.hostView)
    defer { otherView.removeFromSuperview() }

    // 0. 問い合わせ 0→1 件初回到着ではアンカー外 .other でも before.hadInquiries ガードで奪わない（#9）。
    stream.focusCoordinator.preferComposer()
    window.makeFirstResponder(otherView)
    XCTAssertNil(
      stream.focusCoordinator.otherResponderRegion(otherView, in: body.hostView),
      "前提: アンカー外 .other は領域未解決（フォールバック経路）")
    let askLine = try makeSingleChoiceAskLine()
    hub.submitHuman(askLine)
    pumpMain(until: { stream.inquiries.count == 1 }, timeout: Support.timeout)
    _ = try awaitMountedComposerAndDock(stream: stream, window: window)
    nextTurn()
    XCTAssertTrue(
      window.firstResponder === otherView,
      "0→1 初回到着ではアンカー外 .other でも焦点を奪わない")
    XCTAssertEqual(stream.focusCoordinator.preferredRegion, .composer)

    // 1. ライブ中のセッション切替: .other → composer へ同期退避。
    let permLine = try Support.toolLine(
      "Agent", ["role": "worker", "prompt": "!permission gate-other"])
    hub.submitHuman(permLine)
    pumpMain(
      until: { stream.inquiries.count == 2 && stream.sessions.contains { $0.id == "s2" } },
      timeout: Support.timeout)
    let views = try awaitMountedComposerAndDock(stream: stream, window: window)

    window.makeFirstResponder(otherView)
    XCTAssertEqual(stream.focusCoordinator.activeFocus, .none)
    XCTAssertTrue(body.hostView.ownsKeyRouting)
    stream.inspectSession("s2")
    XCTAssertTrue(
      window.firstResponder === views.composer,
      "ライブ中のセッション切替で .other から入力欄へ同期退避する")
    XCTAssertTrue(body.hostView.ownsKeyRouting)
    stream.inspectSession(nil)

    // 2. 問い合わせ交代・!isOtherInputAvailable・問い合わせ全解消での .other 同期退避。
    try verifyOtherFocusEvacuationAcrossInquiryLifecycle(
      env: env, otherView: otherView, views: views)
  }

  private func verifyOtherFocusEvacuationAcrossInquiryLifecycle(
    env: LiveHarnessWindow,
    otherView: NSTextView,
    views: (composer: MessageTextView, dock: HarnessInquiryFocusView)
  ) throws {
    let (window, body, stream, hub) = (env.window, env.body, env.stream, env.hub)
    let (composer, dock) = views
    let questionId = try XCTUnwrap(stream.inquiries.first { !$0.isPermission }?.id)
    let permId = try XCTUnwrap(stream.inquiries.first { $0.isPermission }?.id)

    // 2a. !isOtherInputAvailable（同 ID 問い合わせの再同期でその他欄非表示化）で .other → dock へ同期退避。
    stream.inquiryDock.selectSingleOption(at: 1, focusOtherIfSelected: false)
    XCTAssertTrue(stream.inquiryDock.isOtherInputAvailable)
    let activeBefore = try XCTUnwrap(stream.inquiryDock.activeInquiry)
    window.makeFirstResponder(otherView)
    XCTAssertEqual(stream.focusCoordinator.activeFocus, .none)
    let twoQuestions = HarnessInquiry(
      id: activeBefore.id, sessionId: activeBefore.sessionId,
      kind: .question(questions: [
        HarnessUserQuestion(question: "Q1", header: "H1", options: [], multiSelect: false),
        HarnessUserQuestion(question: "Q2", header: "H2", options: [], multiSelect: false),
      ]))
    stream.inquiries = [twoQuestions] + stream.inquiries.dropFirst()
    stream.syncRuntimeSnapshot()
    XCTAssertEqual(stream.inquiryDock.activeInquiryId, activeBefore.id)
    XCTAssertFalse(stream.inquiryDock.isOtherInputAvailable)
    XCTAssertTrue(
      window.firstResponder === dock,
      "!isOtherInputAvailable 経由の syncRuntimeSnapshot で .other から dock へ同期退避する")
    XCTAssertTrue(body.hostView.ownsKeyRouting)
    stream.inquiries = hub.inquiries
    stream.syncRuntimeSnapshot()

    // 2b. 問い合わせ交代（質問回答 → 残存許可へ切替）で .other → dock へ同期退避。
    window.makeFirstResponder(otherView)
    try hub.answer(inquiryId: questionId, with: .question(answers: ["A"]))
    pumpMain(until: { stream.inquiries.count == 1 }, timeout: Support.timeout)
    XCTAssertTrue(
      window.firstResponder === dock,
      "問い合わせ交代時に .other から dock へ同期退避する")
    XCTAssertTrue(body.hostView.ownsKeyRouting)

    // 2c. 最後の問い合わせ解消（isLive == true）で .other → composer へ同期退避。
    stream.focusCoordinator.preferComposer()
    window.makeFirstResponder(otherView)
    try hub.answer(inquiryId: permId, with: .permission(optionId: "allow"))
    pumpMain(until: { stream.inquiries.isEmpty }, timeout: Support.timeout)
    XCTAssertTrue(
      window.firstResponder === composer,
      "問い合わせ全解消（ライブ中）で .other から入力欄へ同期退避する")
    XCTAssertTrue(body.hostView.ownsKeyRouting)
  }

  /// 非ライブ遷移・非ライブ中のセッション切替・状態パネル遷移における `.other` 焦点からの
  /// `hostView` 同期退避と `ownsKeyRouting` 維持を検証する。
  func testOtherFocusEvacuatesToHostOnNonLiveSessionSwitchAndStatePanel() throws {
    let env = try makeLiveHarnessWindow(withWorkerRole: true)
    let (wc, window, _, body, stream, hub) = (
      env.wc, env.window, env.tab, env.body, env.stream, env.hub
    )
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }
    let otherView = makeUnregisteredOtherView(in: body.hostView)
    defer { otherView.removeFromSuperview() }

    let childLine = try Support.toolLine("Agent", ["role": "worker", "prompt": "!say ok"])
    hub.submitHuman(childLine)
    Support.waitForOutcomes(in: hub, atLeast: 2)
    pumpMain(
      until: { stream.sessions.contains { $0.id == "s2" } }, timeout: Support.timeout)

    // 1. ライブ中 .other 焦点から非ライブ（スナップショット付き .failed）へ遷移 → hostView へ同期退避。
    let snapshot = HarnessConversationSnapshot(
      cwd: hub.cwd,
      sessions: hub.sessions.map { session in
        HarnessFrozenSession(
          id: session.id, seq: session.seq, kind: session.kind, parentId: session.parentId,
          role: session.role, roleSource: session.roleSource, model: session.model,
          entries: hub.entries(forSession: session.id))
      })
    window.makeFirstResponder(otherView)
    body.binding = .failed("crashed-with-snap", snapshot: snapshot)
    XCTAssertFalse(stream.isLive)
    XCTAssertTrue(
      window.firstResponder === body.hostView,
      "非ライブ遷移で .other から hostView へ同期退避する")
    XCTAssertTrue(body.hostView.ownsKeyRouting)

    // 2. 非ライブ（isLive == false）でのセッション切替でも .other → hostView へ同期退避。
    window.makeFirstResponder(otherView)
    stream.inspectSession("s2")
    XCTAssertTrue(
      window.firstResponder === body.hostView,
      "非ライブ中のセッション切替で .other から hostView へ同期退避する")
    XCTAssertTrue(body.hostView.ownsKeyRouting)

    // 3. 状態パネル遷移（.unavailable）でも .other → hostView へ同期退避。
    window.makeFirstResponder(otherView)
    body.binding = .unavailable(.corruptConversation)
    XCTAssertTrue(
      window.firstResponder === body.hostView,
      "状態パネル遷移で .other から hostView へ同期退避する")
    XCTAssertTrue(body.hostView.ownsKeyRouting)
  }

  private func makeUnregisteredOtherView(in hostView: HarnessTabHostView) -> NSTextView {
    let other = NSTextView(frame: NSRect(x: 0, y: 0, width: 100, height: 40))
    hostView.addSubview(other)
    return other
  }

  private func makeSingleChoiceAskLine() throws -> String {
    try Support.toolLine(
      "AskUserQuestion",
      [
        "questions": [
          [
            "question": "選択", "header": "確認",
            "options": [["label": "A", "description": "案A"]], "multiSelect": false,
          ]
        ]
      ])
  }

  private func awaitMountedComposerAndDock(
    stream: HarnessStreamModel,
    window: OrbeWindowFake
  ) throws -> (composer: MessageTextView, dock: HarnessInquiryFocusView) {
    pumpMain(
      until: {
        window.contentView?.layoutSubtreeIfNeeded()
        return stream.focusCoordinator.composerTextView?.window != nil
          && stream.focusCoordinator.dockFocusView?.window != nil
      },
      timeout: Support.timeout)
    return (
      try XCTUnwrap(stream.focusCoordinator.composerTextView),
      try XCTUnwrap(stream.focusCoordinator.dockFocusView)
    )
  }
}
