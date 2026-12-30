import AppKit
import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessWindowFocusAndRoutingTests {
  func testInitialInquiryPreservesStreamOtherAndRegionIsolationHolds() throws {
    let env = try makeLiveHarnessWindow(withWorkerAgent: true)
    let (wc, window, _, body, stream, hub) = (
      env.wc, env.window, env.tab, env.body, env.stream, env.hub
    )
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }
    _ = try awaitMountedComposer(stream: stream, window: window)
    let streamAnchor = try awaitRegionAnchor(.stream, stream: stream, window: window)
    let streamOther = makeRegionOtherView(
      matching: streamAnchor, in: body.hostView, withSelection: true)
    defer { streamOther.removeFromSuperview() }
    XCTAssertEqual(
      stream.focusCoordinator.otherResponderRegion(streamOther, in: body.hostView), .stream)
    XCTAssertNil(stream.focusCoordinator.streamFocusScope(of: streamOther, in: body.hostView))

    try verifyInitialInquiryArrivalDoesNotStealStreamOther(env: env, streamOther: streamOther)

    let permS2Line = try Support.toolLine(
      "Agent", ["agent": "worker", "prompt": "!permission s2-perm"])
    hub.submitHuman("!terminal-delta td1 run-cmd log-output\n\(permS2Line)")
    let permS2 = try Support.waitForPermission(in: hub, title: "s2-perm")
    pumpMain(
      until: { stream.inquiries.count == 2 && stream.sessions.contains { $0.id == "s2" } },
      timeout: Support.timeout)
    let dock = try awaitMountedDockFocus(stream: stream, window: window)
    let dockAnchor = try awaitRegionAnchor(.dock, stream: stream, window: window)
    let dockOther = makeRegionOtherView(matching: dockAnchor, in: body.hostView)
    defer { dockOther.removeFromSuperview() }
    XCTAssertEqual(
      stream.focusCoordinator.otherResponderRegion(dockOther, in: body.hostView), .dock)

    try verifyStreamTriggersEvacuateOnlyStreamOther(
      env: env, dock: dock, others: (streamOther, dockOther), keepDockPermId: permS2.id)
    try verifyDockTriggersEvacuateOnlyDockOther(
      env: env, dock: dock, streamOther: streamOther, dockOther: dockOther)
  }

  private func verifyInitialInquiryArrivalDoesNotStealStreamOther(
    env: LiveHarnessWindow,
    streamOther: NSTextView
  ) throws {
    let (window, body, stream, hub) = (env.window, env.body, env.stream, env.hub)
    stream.focusCoordinator.preferComposer()
    window.makeFirstResponder(streamOther)
    XCTAssertTrue(window.firstResponder === streamOther)
    XCTAssertEqual(stream.focusCoordinator.preferredRegion, .composer)
    XCTAssertTrue(body.hostView.ownsKeyRouting)

    let askLine = try Support.toolLine(
      "AskUserQuestion",
      [
        "questions": [
          [
            "question": "方針", "header": "確認",
            "options": [["label": "A", "description": "案A"]], "multiSelect": false,
          ]
        ]
      ])
    hub.submitHuman(askLine)
    pumpMain(until: { stream.inquiries.count == 1 }, timeout: Support.timeout)
    _ = try awaitMountedDockFocus(stream: stream, window: window)
    nextTurn()
    XCTAssertTrue(
      window.firstResponder === streamOther,
      "0→1 初回問い合わせ到着およびドック接続後もストリーム .other を奪わない")
    XCTAssertEqual(
      stream.focusCoordinator.preferredRegion, .composer,
      "0→1 初回問い合わせ到着で preferredRegion == .composer を上書きしない")
    XCTAssertTrue(body.hostView.ownsKeyRouting)
  }

  private func verifyStreamTriggersEvacuateOnlyStreamOther(
    env: LiveHarnessWindow,
    dock: HarnessInquiryFocusView,
    others: (stream: NSTextView, dock: NSTextView),
    keepDockPermId: String
  ) throws {
    let (window, body, stream) = (env.window, env.body, env.stream)
    let (streamOther, dockOther) = (others.stream, others.dock)
    let logId = try XCTUnwrap(
      stream.displayedItems.first { item in
        switch item.kind {
        case .log(let log): return log.isExpandable
        case .workGroup(let group): return group.isExpandable
        default: return false
        }
      }?.id)

    window.makeFirstResponder(dockOther)
    stream.inspectSession("s2")
    XCTAssertTrue(window.firstResponder === dockOther, "セッション切替でドック .other を壊さない")
    window.makeFirstResponder(streamOther)
    stream.inspectSession(nil)
    XCTAssertTrue(
      window.firstResponder === dock,
      "確認カード単体表示中のセッション切替でストリーム .other を確認カード本体へ退避する")
    XCTAssertEqual(stream.focusCoordinator.preferredRegion, .inquiryDock)
    XCTAssertTrue(body.hostView.ownsKeyRouting)

    window.makeFirstResponder(streamOther)
    stream.evacuateOtherInStream(removing: .targets(itemIds: [], expandedIds: []))
    XCTAssertTrue(window.firstResponder === streamOther, "除去対象が空のときは未帰属の選択を維持する")
    stream.toggleLogExpanded(logId)
    XCTAssertTrue(window.firstResponder === streamOther, "ログ展開時は退避しない")
    window.makeFirstResponder(dockOther)
    stream.toggleLogExpanded(logId)
    XCTAssertTrue(window.firstResponder === dockOther, "ログ個別折りたたみでドック .other を壊さない")
    stream.toggleLogExpanded(logId)
    window.makeFirstResponder(streamOther)
    stream.toggleLogExpanded(logId)
    XCTAssertTrue(
      window.firstResponder === dock, "ログの個別折りたたみで未帰属のフォーカスを確認カード本体へ退避する")
    XCTAssertTrue(body.hostView.ownsKeyRouting)

    window.makeFirstResponder(streamOther)
    stream.toggleExpandAllLogs()
    XCTAssertTrue(window.firstResponder === streamOther, "全展開時は退避しない")
    window.makeFirstResponder(dockOther)
    stream.toggleExpandAllLogs()
    XCTAssertTrue(window.firstResponder === dockOther, "⌃O 全折りたたみでドック .other を壊さない")
    stream.toggleExpandAllLogs()
    window.makeFirstResponder(streamOther)
    stream.toggleExpandAllLogs()
    XCTAssertTrue(
      window.firstResponder === dock, "一括折りたたみで未帰属のフォーカスを確認カード本体へ退避する")
    XCTAssertTrue(body.hostView.ownsKeyRouting)

    try verifyPendingClearedEvacuatesOnlyStreamOther(
      env: env, others: (streamOther, dockOther), keepDockPermId: keepDockPermId)
  }

  private func verifyPendingClearedEvacuatesOnlyStreamOther(
    env: LiveHarnessWindow,
    others: (stream: NSTextView, dock: NSTextView),
    keepDockPermId: String
  ) throws {
    let (window, body, stream, hub) = (env.window, env.body, env.stream, env.hub)
    let (streamOther, dockOther) = (others.stream, others.dock)
    let questionId = try XCTUnwrap(stream.inquiries.first { !$0.isPermission }?.id)
    try hub.answer(inquiryId: questionId, with: .question(answers: ["A"]))
    pumpMain(until: { stream.inquiries.count == 1 }, timeout: Support.timeout)
    XCTAssertEqual(stream.inquiryDock.activeInquiryId, keepDockPermId)

    hub.submitHuman(
      "!running hold-p1-id hold-p1\n!say pending-1\n!permission-for hold-p1-id hold-p1")
    let p1 = try Support.waitForPermission(in: hub, title: "hold-p1", sessionId: "s1")
    pumpMain(until: { !stream.pendingProjection.messageBlocks.isEmpty }, timeout: Support.timeout)
    XCTAssertEqual(stream.inquiryDock.activeInquiryId, keepDockPermId)
    window.makeFirstResponder(dockOther)
    try hub.answer(inquiryId: p1.id, with: .permission(optionId: "allow"))
    pumpMain(until: { stream.pendingProjection.messageBlocks.isEmpty }, timeout: Support.timeout)
    XCTAssertTrue(window.firstResponder === dockOther, "進行中出力の消滅でドック .other を壊さない")

    expandMinimalComposerDuringInquiry("draft", stream: stream)
    let composer = try awaitMountedComposer(stream: stream, window: window)
    stream.composer.updateDraftFromUser("")
    hub.submitHuman(
      "!running hold-p2-id hold-p2\n!say pending-2\n!permission-for hold-p2-id hold-p2")
    let p2 = try Support.waitForPermission(in: hub, title: "hold-p2", sessionId: "s1")
    pumpMain(until: { !stream.pendingProjection.messageBlocks.isEmpty }, timeout: Support.timeout)
    window.makeFirstResponder(streamOther)
    stream.rebuildDisplayedItems()
    XCTAssertTrue(window.firstResponder === streamOther, "同じ表示列の再構築では未帰属のフォーカスを維持する")
    try hub.answer(inquiryId: p2.id, with: .permission(optionId: "allow"))
    pumpMain(until: { stream.pendingProjection.messageBlocks.isEmpty }, timeout: Support.timeout)
    XCTAssertTrue(
      window.firstResponder === composer, "生成中の回答の消滅で未帰属のフォーカスを入力欄へ退避する")
    XCTAssertTrue(body.hostView.ownsKeyRouting)
  }

  private func verifyDockTriggersEvacuateOnlyDockOther(
    env: LiveHarnessWindow,
    dock: HarnessInquiryFocusView,
    streamOther: NSTextView,
    dockOther: NSTextView
  ) throws {
    let (window, body, stream, hub) = (env.window, env.body, env.stream, env.hub)
    let permId = try XCTUnwrap(stream.inquiryDock.activeInquiryId)
    XCTAssertTrue(stream.inquiryDock.activeInquiry?.isPermission == true)

    window.makeFirstResponder(dockOther)
    stream.inquiryDock.togglePermissionRawInput()
    XCTAssertTrue(window.firstResponder === dockOther, "rawInput 展開時は退避しない")
    window.makeFirstResponder(streamOther)
    stream.inquiryDock.togglePermissionRawInput()
    XCTAssertTrue(window.firstResponder === streamOther, "rawInput 折りたたみでストリーム .other を壊さない")
    stream.inquiryDock.togglePermissionRawInput()
    window.makeFirstResponder(dockOther)
    stream.inquiryDock.togglePermissionRawInput()
    XCTAssertTrue(window.firstResponder === dock, "rawInput 折りたたみでドック .other をドック本体へ退避")
    XCTAssertTrue(body.hostView.ownsKeyRouting)

    let qId = try verifyOtherUnavailableRegionIsolation(
      env: env, dock: dock, streamOther: streamOther, dockOther: dockOther, hub: hub)

    try verifyInquirySwitchAndEmptiedRegionIsolation(
      env: env, others: (streamOther, dockOther),
      inquiryIds: (question: qId, remainingPerm: permId))
  }

  private func verifyOtherUnavailableRegionIsolation(
    env: LiveHarnessWindow,
    dock: HarnessInquiryFocusView,
    streamOther: NSTextView,
    dockOther: NSTextView,
    hub: HarnessHub
  ) throws -> String {
    let (window, stream) = (env.window, env.stream)
    let askLine = try Support.toolLine(
      "AskUserQuestion",
      [
        "questions": [
          [
            "question": "切替検証", "header": "質問",
            "options": [["label": "A", "description": ""]], "multiSelect": false,
          ]
        ]
      ])
    hub.submitHuman(askLine)
    pumpMain(until: { stream.inquiries.count == 2 }, timeout: Support.timeout)
    let qId = try XCTUnwrap(stream.inquiries.first { !$0.isPermission }?.id)
    stream.inquiryDock.selectInquiry(forSession: "s1")
    XCTAssertEqual(stream.inquiryDock.activeInquiryId, qId)

    let qTwo = HarnessInquiry(
      id: qId, sessionId: "s1",
      kind: .question(questions: [
        HarnessUserQuestion(question: "Q1", header: "H1", options: [], multiSelect: false),
        HarnessUserQuestion(question: "Q2", header: "H2", options: [], multiSelect: false),
      ]))
    stream.inquiryDock.selectSingleOption(at: 1, focusOtherIfSelected: false)
    XCTAssertTrue(stream.inquiryDock.isOtherInputAvailable)
    window.makeFirstResponder(streamOther)
    stream.inquiries = [qTwo] + stream.inquiries.filter { $0.id != qId }
    stream.syncRuntimeSnapshot()
    XCTAssertTrue(
      window.firstResponder === streamOther, "!isOtherInputAvailable でストリーム .other を壊さない")
    stream.inquiries = hub.inquiries
    stream.syncRuntimeSnapshot()

    stream.inquiryDock.selectSingleOption(at: 1, focusOtherIfSelected: false)
    window.makeFirstResponder(dockOther)
    stream.inquiries = [qTwo] + stream.inquiries.filter { $0.id != qId }
    stream.syncRuntimeSnapshot()
    XCTAssertTrue(
      window.firstResponder === dock, "!isOtherInputAvailable でドック .other をドック本体へ退避")
    stream.inquiries = hub.inquiries
    stream.syncRuntimeSnapshot()
    return qId
  }

  private func verifyInquirySwitchAndEmptiedRegionIsolation(
    env: LiveHarnessWindow,
    others: (stream: NSTextView, dock: NSTextView),
    inquiryIds: (question: String, remainingPerm: String)
  ) throws {
    let (window, body, stream, hub) = (env.window, env.body, env.stream, env.hub)
    let (streamOther, dockOther) = (others.stream, others.dock)
    window.makeFirstResponder(streamOther)
    try hub.answer(inquiryId: inquiryIds.question, with: .question(answers: ["A"]))
    pumpMain(until: { stream.inquiries.count == 1 }, timeout: Support.timeout)
    XCTAssertTrue(window.firstResponder === streamOther, "問い合わせ交代でストリーム .other を壊さない")

    try hub.answer(inquiryId: inquiryIds.remainingPerm, with: .permission(optionId: "allow"))
    pumpMain(until: { stream.inquiries.isEmpty }, timeout: Support.timeout)
    XCTAssertTrue(window.firstResponder === streamOther, "問い合わせ全解消でストリーム .other を壊さない")

    let pA = try Support.toolLine("Agent", ["agent": "worker", "prompt": "!permission sw-a"])
    hub.submitHuman("\(pA)\n!permission sw-b")
    let permA = try Support.waitForPermission(in: hub, title: "sw-a")
    let permB = try Support.waitForPermission(in: hub, title: "sw-b")
    pumpMain(until: { stream.inquiries.count == 2 }, timeout: Support.timeout)
    let dock = try awaitMountedDockFocus(stream: stream, window: window)
    let firstId = try XCTUnwrap(stream.inquiryDock.activeInquiryId)
    let secondId = firstId == permA.id ? permB.id : permA.id

    window.makeFirstResponder(dockOther)
    try hub.answer(inquiryId: firstId, with: .permission(optionId: "allow"))
    pumpMain(until: { stream.inquiries.count == 1 }, timeout: Support.timeout)
    XCTAssertTrue(window.firstResponder === dock, "問い合わせ交代でドック .other をドック本体へ退避")
    XCTAssertTrue(body.hostView.ownsKeyRouting)

    window.makeFirstResponder(dockOther)
    try hub.answer(inquiryId: secondId, with: .permission(optionId: "allow"))
    pumpMain(until: { stream.inquiries.isEmpty }, timeout: Support.timeout)
    _ = try awaitComposerLanding(
      stream: stream, window: window, "問い合わせ全解消でドック .other を再マウントした入力欄へ退避")
    XCTAssertTrue(body.hostView.ownsKeyRouting)
  }

  func awaitMountedComposer(
    stream: HarnessStreamModel,
    window: OrbeWindowFake
  ) throws -> MessageTextView {
    pumpMain(
      until: {
        window.contentView?.layoutSubtreeIfNeeded()
        return stream.focusCoordinator.composerTextView?.window != nil
      },
      timeout: Support.timeout, "composerTextView マウント")
    return try XCTUnwrap(stream.focusCoordinator.composerTextView)
  }

  func awaitComposerLanding(
    stream: HarnessStreamModel,
    window: OrbeWindowFake,
    _ message: String
  ) throws -> MessageTextView {
    pumpMain(
      until: {
        window.contentView?.layoutSubtreeIfNeeded()
        guard let composer = stream.focusCoordinator.composerTextView else { return false }
        return composer.window != nil && window.firstResponder === composer
      },
      timeout: Support.timeout, message)
    return try XCTUnwrap(stream.focusCoordinator.composerTextView)
  }
}
