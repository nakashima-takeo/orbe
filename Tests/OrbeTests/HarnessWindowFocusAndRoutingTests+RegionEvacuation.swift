import AppKit
import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 領域アンカー（`.stream`/`.dock`）を用いた領域別フォーカス退避不変条件
/// （#9 初回問い合わせ非強奪・#21 領域分離・#22 ログ折りたたみ／`rawInput` 折りたたみ／進行中回答の消滅）を守る。
extension HarnessWindowFocusAndRoutingTests {
  /// 問い合わせ 0→1 初回到着でストリーム `.other` と `preferredRegion` を奪わず（#9）、
  /// ドック側・ストリーム側それぞれの除去契機で該当領域の `.other` のみ退避し別領域を壊さない（#21, #22）。
  func testInitialInquiryPreservesStreamOtherAndRegionIsolationHolds() throws {
    let env = try makeLiveHarnessWindow(withWorkerRole: true)
    let (wc, window, _, body, stream, hub) = (
      env.wc, env.window, env.tab, env.body, env.stream, env.hub
    )
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }
    _ = try awaitMountedComposer(stream: stream, window: window)
    let streamAnchor = try awaitRegionAnchor(.stream, stream: stream, window: window)
    let streamOther = makeRegionOtherView(matching: streamAnchor, in: body.hostView)
    defer { streamOther.removeFromSuperview() }
    XCTAssertEqual(
      stream.focusCoordinator.otherResponderRegion(streamOther, in: body.hostView), .stream)

    try verifyInitialInquiryArrivalDoesNotStealStreamOther(env: env, streamOther: streamOther)

    let permS2Line = try Support.toolLine(
      "Agent", ["role": "worker", "prompt": "!permission s2-perm"])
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
      env: env, streamOther: streamOther, dockOther: dockOther, keepDockPermId: permS2.id)
    try verifyDockTriggersEvacuateOnlyDockOther(
      env: env, dock: dock, streamOther: streamOther, dockOther: dockOther)
  }

  // MARK: - Stream & Dock Region Isolation Helpers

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
    streamOther: NSTextView,
    dockOther: NSTextView,
    keepDockPermId: String
  ) throws {
    let (window, body, stream) = (env.window, env.body, env.stream)
    let logId = try XCTUnwrap(
      stream.displayedItems.first { item in
        switch item.kind {
        case .log(let log): return log.isExpandable
        case .workGroup(let group): return group.isExpandable
        default: return false
        }
      }?.id)

    // 1. セッション切替: dock .other は維持、stream .other は composer へ退避。
    window.makeFirstResponder(dockOther)
    stream.inspectSession("s2")
    XCTAssertTrue(window.firstResponder === dockOther, "セッション切替でドック .other を壊さない")
    window.makeFirstResponder(streamOther)
    stream.inspectSession(nil)
    XCTAssertTrue(
      window.firstResponder === body.hostView,
      "入力欄が畳まれた確認待ち中のセッション切替でストリーム .other をホストへ退避する")
    XCTAssertTrue(body.hostView.ownsKeyRouting)

    // 2. ログ個別折りたたみ（展開は非退避、折りたたみは stream のみ退避し dock 維持）。
    window.makeFirstResponder(streamOther)
    stream.toggleLogExpanded(logId)
    XCTAssertTrue(window.firstResponder === streamOther, "ログ展開時は退避しない")
    window.makeFirstResponder(dockOther)
    stream.toggleLogExpanded(logId)
    XCTAssertTrue(window.firstResponder === dockOther, "ログ個別折りたたみでドック .other を壊さない")
    stream.toggleLogExpanded(logId)
    window.makeFirstResponder(streamOther)
    stream.toggleLogExpanded(logId)
    XCTAssertTrue(
      window.firstResponder === body.hostView, "ログ個別折りたたみでストリーム .other をホストへ退避する")
    XCTAssertTrue(body.hostView.ownsKeyRouting)

    // 3. ⌃O 全折りたたみ（全展開は非退避、全折りたたみは stream のみ退避し dock 維持）。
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
      window.firstResponder === body.hostView, "⌃O 全折りたたみでストリーム .other をホストへ退避する")
    XCTAssertTrue(body.hostView.ownsKeyRouting)

    // 4. 進行中出力の非空→空（s2 許可を錨に保ちつつ s1 の進行中出力を完了させる）。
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

    // 4a. dock .other 焦点中に s1 の進行中出力が非空→空になっても dock .other を壊さない。
    hub.submitHuman("!say pending-1\n!permission hold-p1")
    let p1 = try Support.waitForPermission(in: hub, title: "hold-p1", sessionId: "s1")
    pumpMain(until: { !stream.pendingProjection.segments.isEmpty }, timeout: Support.timeout)
    XCTAssertEqual(stream.inquiryDock.activeInquiryId, keepDockPermId)
    window.makeFirstResponder(dockOther)
    try hub.answer(inquiryId: p1.id, with: .permission(optionId: "allow"))
    pumpMain(until: { stream.pendingProjection.segments.isEmpty }, timeout: Support.timeout)
    XCTAssertTrue(window.firstResponder === dockOther, "進行中出力の消滅でドック .other を壊さない")

    // 4b. stream .other 焦点中に s1 の進行中回答が消滅すると、予約入力を展開していれば入力欄へ同期退避する。
    stream.setComposerExpandedDuringInquiry(true)
    let composer = try awaitMountedComposer(stream: stream, window: window)
    hub.submitHuman("!say pending-2\n!permission hold-p2")
    let p2 = try Support.waitForPermission(in: hub, title: "hold-p2", sessionId: "s1")
    pumpMain(until: { !stream.pendingProjection.segments.isEmpty }, timeout: Support.timeout)
    window.makeFirstResponder(streamOther)
    try hub.answer(inquiryId: p2.id, with: .permission(optionId: "allow"))
    pumpMain(until: { stream.pendingProjection.segments.isEmpty }, timeout: Support.timeout)
    XCTAssertTrue(
      window.firstResponder === composer, "進行中回答の消滅でストリーム .other を入力欄へ退避する")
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

    // 1. 許可ドック rawInput 折りたたみ: 展開は非退避、折りたたみは dock のみ退避し stream 維持。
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

    // 2. !isOtherInputAvailable: stream .other は維持、dock .other は dock 本体へ退避。
    let qId = try verifyOtherUnavailableRegionIsolation(
      env: env, dock: dock, streamOther: streamOther, dockOther: dockOther, hub: hub)

    // 3. 問い合わせ交代・全解消: stream .other は維持、dock .other は交代→dock・全解消→composer へ退避。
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

    let pA = try Support.toolLine("Agent", ["role": "worker", "prompt": "!permission sw-a"])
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

  // MARK: - Shared Region Anchor Helpers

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

  /// 遅延着地（`pendingComposerFocus`）で再マウント後の入力欄へ実 `firstResponder` が移るのを待つ。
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

  func awaitMountedDockFocus(
    stream: HarnessStreamModel,
    window: OrbeWindowFake
  ) throws -> HarnessInquiryFocusView {
    pumpMain(
      until: {
        window.contentView?.layoutSubtreeIfNeeded()
        return stream.focusCoordinator.dockFocusView?.window != nil
      },
      timeout: Support.timeout, "dockFocusView マウント")
    return try XCTUnwrap(stream.focusCoordinator.dockFocusView)
  }

  /// 予約入力を展開し、入力欄・確認カード・その他欄の実 NSView がそろってマウントされるのを待つ。
  func awaitFourRegionViews(
    stream: HarnessStreamModel, window: NSWindow
  ) throws -> FourRegionViews {
    // 確認待ち中の入力欄は畳まれて到着するため、予約入力を展開して 4 域をそろえる。
    stream.setComposerExpandedDuringInquiry(true)
    pumpMain(
      until: {
        window.contentView?.layoutSubtreeIfNeeded()
        return stream.focusCoordinator.composerTextView?.window != nil
          && stream.focusCoordinator.dockFocusView?.window != nil
          && stream.focusCoordinator.dockOtherTextView?.window != nil
      },
      timeout: Support.timeout, "4 域の実 NSView がウィンドウへマウントされる")
    return FourRegionViews(
      composer: try XCTUnwrap(stream.focusCoordinator.composerTextView),
      dock: try XCTUnwrap(stream.focusCoordinator.dockFocusView),
      dockOther: try XCTUnwrap(stream.focusCoordinator.dockOtherTextView))
  }

  func awaitRegionAnchor(
    _ region: HarnessFocusCoordinator.ContentRegion,
    stream: HarnessStreamModel,
    window: OrbeWindowFake
  ) throws -> NSView {
    pumpMain(
      until: {
        window.contentView?.layoutSubtreeIfNeeded()
        guard let anchor = stream.focusCoordinator.anchorView(for: region),
          anchor.window != nil, !anchor.isHiddenOrHasHiddenAncestor
        else { return false }
        return anchor.bounds.width > 0 && anchor.bounds.height > 0
      },
      timeout: Support.timeout, "領域アンカー \(region) の非空レイアウト完了")
    return try XCTUnwrap(stream.focusCoordinator.anchorView(for: region))
  }

  func makeRegionOtherView(
    matching anchor: NSView,
    in hostView: HarnessTabHostView
  ) -> NSTextView {
    let rect = anchor.convert(anchor.bounds, to: hostView)
    let other = NSTextView(frame: rect)
    hostView.addSubview(other)
    return other
  }
}
