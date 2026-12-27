import AppKit
import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class HarnessStreamNavigationAndKeyTests: OrbeTestCase {
  typealias Support = HarnessEngineTestSupport

  override func setUpWithError() throws {
    try super.setUpWithError()
    AppStatePersistence.save(
      AppStateFile(cachedShellPath: "/usr/bin:/bin", preferredLanguage: "ja"))
  }

  func testTurnNavigatorCoversZeroTurnsPreTurnItemAnchorMidTurnRapidClampAndUnrendered() {
    XCTAssertNil(
      HarnessTurnNavigator.nextTarget(
        direction: .previous, turnAnchorIDs: [], topVisibleItem: nil, lastJumpedIndex: nil))
    XCTAssertNil(
      HarnessTurnNavigator.nextTarget(
        direction: .next, turnAnchorIDs: [], topVisibleItem: nil, lastJumpedIndex: nil))

    let anchors = ["t0", "t1", "t2"]

    let preTurnTop = HarnessTurnNavigator.VisibleItem(turnIndex: nil, isTurnAnchor: false)
    XCTAssertEqual(
      HarnessTurnNavigator.nextTarget(
        direction: .previous, turnAnchorIDs: anchors, topVisibleItem: preTurnTop,
        lastJumpedIndex: nil
      ), .init(index: 0, id: "t0"))
    XCTAssertEqual(
      HarnessTurnNavigator.nextTarget(
        direction: .next, turnAnchorIDs: anchors, topVisibleItem: preTurnTop, lastJumpedIndex: nil),
      .init(index: 0, id: "t0"))

    let atAnchor1 = HarnessTurnNavigator.VisibleItem(turnIndex: 1, isTurnAnchor: true)
    XCTAssertEqual(
      HarnessTurnNavigator.nextTarget(
        direction: .previous, turnAnchorIDs: anchors, topVisibleItem: atAnchor1,
        lastJumpedIndex: nil), .init(index: 0, id: "t0"))
    XCTAssertEqual(
      HarnessTurnNavigator.nextTarget(
        direction: .next, turnAnchorIDs: anchors, topVisibleItem: atAnchor1, lastJumpedIndex: nil),
      .init(index: 2, id: "t2"))
    let atAnchor0 = HarnessTurnNavigator.VisibleItem(turnIndex: 0, isTurnAnchor: true)
    XCTAssertEqual(
      HarnessTurnNavigator.nextTarget(
        direction: .previous, turnAnchorIDs: anchors, topVisibleItem: atAnchor0,
        lastJumpedIndex: nil), .init(index: 0, id: "t0"))
    let atAnchor2 = HarnessTurnNavigator.VisibleItem(turnIndex: 2, isTurnAnchor: true)
    XCTAssertEqual(
      HarnessTurnNavigator.nextTarget(
        direction: .next, turnAnchorIDs: anchors, topVisibleItem: atAnchor2, lastJumpedIndex: nil),
      .init(index: 2, id: "t2"))

    let midTurn1 = HarnessTurnNavigator.VisibleItem(turnIndex: 1, isTurnAnchor: false)
    XCTAssertEqual(
      HarnessTurnNavigator.nextTarget(
        direction: .previous, turnAnchorIDs: anchors, topVisibleItem: midTurn1, lastJumpedIndex: nil
      ), .init(index: 1, id: "t1"))
    XCTAssertEqual(
      HarnessTurnNavigator.nextTarget(
        direction: .next, turnAnchorIDs: anchors, topVisibleItem: midTurn1, lastJumpedIndex: nil),
      .init(index: 2, id: "t2"))

    XCTAssertEqual(
      HarnessTurnNavigator.nextTarget(
        direction: .next, turnAnchorIDs: anchors, topVisibleItem: atAnchor0, lastJumpedIndex: 2),
      .init(index: 2, id: "t2"))
    XCTAssertEqual(
      HarnessTurnNavigator.nextTarget(
        direction: .previous, turnAnchorIDs: anchors, topVisibleItem: nil, lastJumpedIndex: nil),
      .init(index: 2, id: "t2"))
    XCTAssertEqual(
      HarnessTurnNavigator.nextTarget(
        direction: .next, turnAnchorIDs: anchors, topVisibleItem: nil, lastJumpedIndex: nil),
      .init(index: 0, id: "t0"))
  }

  func testTurnAnchorsFollowParentVsChildAgentAndManualScrollClearsRapidCursor() throws {
    let model = makeMultiSessionTurnModel()

    XCTAssertEqual(model.displayedTurnAnchorIDs.count, 2, "親 s1 のターン起点は human + skill の 2 件")
    let turn1BodyId = try XCTUnwrap(
      model.displayedItems.first { $0.turnIndex == 1 && !$0.isTurnAnchor }?.id)
    model.updateItemVisibility(itemId: turn1BodyId, isVisible: true, in: "s1")

    model.jumpTurn(.previous)
    XCTAssertEqual(
      model.sessionStates["s1"]?.scrollRequest?.targetId, model.displayedTurnAnchorIDs[1])
    model.jumpTurn(.previous)
    XCTAssertEqual(
      model.sessionStates["s1"]?.scrollRequest?.targetId, model.displayedTurnAnchorIDs[0])
    model.jumpTurn(.previous)
    XCTAssertEqual(
      model.sessionStates["s1"]?.scrollRequest?.targetId, model.displayedTurnAnchorIDs[0])

    model.markUserScrollStarted(in: "s1")
    model.jumpTurn(.previous)
    XCTAssertEqual(
      model.sessionStates["s1"]?.scrollRequest?.targetId, model.displayedTurnAnchorIDs[1],
      "手動スクロール後は lastJumpedTurnIndex が解除され可視ターン 1 の先頭へ戻る")

    model.inspectSession("s2")
    XCTAssertEqual(model.displayedTurnAnchorIDs.count, 2, "子 s2 のターン起点は fromParent の 2 件")
    XCTAssertEqual(
      model.scrollTracker(for: "s1").visibleItemIDs, [turn1BodyId],
      "セッション切替後も親 s1 の可視追跡状態が独立保持される")
  }

  func testLogExpandOverridesToggleExpandAllBreadcrumbsAndPendingFocusInquiryConsumption() throws {
    let model = makeMultiSessionTurnModel()
    model.toggleLogExpanded("log-a", in: "s1")
    XCTAssertTrue(model.isLogExpanded("log-a", in: "s1"))
    XCTAssertFalse(model.isLogExpanded("log-a", in: "s2"), "個別展開は他セッションへ漏れない")

    model.toggleExpandAllLogs()
    XCTAssertTrue(model.expandAllLogs)
    XCTAssertTrue(model.isLogExpanded("log-b", in: "s2"))
    model.toggleLogExpanded("log-a", in: "s1")
    XCTAssertFalse(model.isLogExpanded("log-a", in: "s1"))
    model.toggleExpandAllLogs()
    XCTAssertFalse(model.expandAllLogs)
    XCTAssertFalse(model.isLogExpanded("log-a", in: "s1"))

    let panelModel = HarnessStreamModel.preview(screenMode: .statePanel(.dormant))
    panelModel.toggleExpandAllLogs()
    XCTAssertFalse(panelModel.expandAllLogs, "状態パネル表示中は ⌃O で展開状態を変えない")

    XCTAssertTrue(model.breadcrumbs.isEmpty, "親 s1 閲覧時はパンくず非表示")
    model.inspectSession("s999")
    XCTAssertNil(model.inspectedSessionId, "未知セッション ID は無視する")
    model.inspectSession("s6")
    XCTAssertEqual(model.breadcrumbs.map(\.id), ["s1", "s2", "s6"])
    XCTAssertEqual(model.breadcrumbs.map(\.targetSessionId), [nil, "s2", "s6"])
    XCTAssertEqual(
      model.breadcrumbs.map(\.label),
      [.key(.harnessBreadcrumbRootLabel), .raw("plan"), .raw("spec-check")])
    XCTAssertEqual(model.breadcrumbs.map(\.isCurrent), [false, false, true])
    XCTAssertEqual(
      model.breadcrumbs.map(\.modelPair),
      [nil, nil, .modelPair(kind: .agy, model: "gemini-3-pro")],
      "モデル対は現在ノードのみに添える")

    model.previewSource = HarnessStreamModel.PreviewSource(
      screenMode: .stream(banner: nil), cwd: "/Users/demo/orbe",
      sessions: model.sessions.filter { $0.id != "s6" },
      entriesBySession: model.previewSource?.entriesBySession ?? [:],
      pendingBySession: ["s1": [.message(text: "親の進行中出力")]],
      activeGroupsByParent: [:], inquiries: [], waitsBySession: [:]
    )
    model.scrollTracker(for: "s1").lastJumpedTurnIndex = 0
    model.requestScroll(
      to: "stale-anchor", anchor: .top, animated: true, origin: .userJump, in: "s1")
    model.sessions = model.sessions.filter { $0.id != "s6" }
    model.handleBodyChange(.hubEvent(.sessionsChanged))
    XCTAssertNil(model.inspectedSessionId, "閲覧中セッション消滅時は親 s1 へ戻る")
    XCTAssertNil(model.scrollTracker(for: "s1").lastJumpedTurnIndex, "親復帰時にターンカーソルをクリアする")
    XCTAssertNil(model.sessionStates["s1"]?.scrollRequest, "親復帰時に旧スクロール要求をクリアする")
    if case .assistantMessage(let blocks, _)? = model.displayedItems.first(where: {
      $0.id == "p-message-0"
    })?.kind {
      XCTAssertEqual(blocks.first?.plainText, "親の進行中出力", "親復帰時に親の進行中出力を再構築する")
    } else {
      XCTFail("親復帰後に親 s1 の進行中出力が表示されるべき")
    }

    try verifyPendingFocusInquiryConsumedOnModelInit()
  }

  func testKeyActionSeparatesKeyEquivalentFromLocalKeyDownAndRejectsExtraModifiers() {
    let up = String(UnicodeScalar(NSEvent.SpecialKey.upArrow.rawValue)!)
    let down = String(UnicodeScalar(NSEvent.SpecialKey.downArrow.rawValue)!)

    let optUp = NSEvent.key(up, .option)
    let optDown = NSEvent.key(down, .option)
    let ctrlO = NSEvent.key("o", .control)
    let ctrlS = NSEvent.key("s", .control)
    let cmdOptUp = NSEvent.key(up, [.command, .option])
    let cmdOptDown = NSEvent.key(down, [.command, .option])

    XCTAssertEqual(HarnessStreamKeyAction.localKeyDown(for: optUp), .jumpPreviousTurn)
    XCTAssertEqual(HarnessStreamKeyAction.localKeyDown(for: optDown), .jumpNextTurn)
    XCTAssertEqual(HarnessStreamKeyAction.localKeyDown(for: ctrlO), .toggleExpandAllLogs)
    XCTAssertEqual(HarnessStreamKeyAction.localKeyDown(for: ctrlS), .stash)
    XCTAssertNil(HarnessStreamKeyAction.keyEquivalent(for: optUp), "⌥↑ は keyEquivalent で処理しない")
    XCTAssertNil(HarnessStreamKeyAction.keyEquivalent(for: optDown), "⌥↓ は keyEquivalent で処理しない")
    XCTAssertNil(HarnessStreamKeyAction.keyEquivalent(for: ctrlO), "⌃O は keyEquivalent で処理しない")
    XCTAssertNil(HarnessStreamKeyAction.keyEquivalent(for: ctrlS), "⌃S は keyEquivalent で処理しない")

    XCTAssertEqual(HarnessStreamKeyAction.keyEquivalent(for: cmdOptUp), .cyclePreviousSession)
    XCTAssertEqual(HarnessStreamKeyAction.keyEquivalent(for: cmdOptDown), .cycleNextSession)
    XCTAssertNil(HarnessStreamKeyAction.localKeyDown(for: cmdOptUp), "⌘⌥↑ は localKeyDown で処理しない")
    XCTAssertNil(HarnessStreamKeyAction.localKeyDown(for: cmdOptDown), "⌘⌥↓ は localKeyDown で処理しない")

    for rejected in [
      NSEvent.key(up, [.option, .shift]),
      NSEvent.key(down, [.command, .option, .shift]),
      NSEvent.key("o", [.control, .shift]),
      NSEvent.key(up, [.control, .option]),
      NSEvent.key("o", .command),
      NSEvent.key("o", .option),
      NSEvent.key("s", [.control, .shift]),
      NSEvent.key("s", .command),
    ] {
      XCTAssertNil(HarnessStreamKeyAction.action(for: rejected), "余分または不一致の修飾キーは発火しない")
    }
  }

  private func verifyPendingFocusInquiryConsumedOnModelInit() throws {
    let registry = HarnessHubRegistry()
    defer { Support.shutdownAll(registry) }
    let provider = StubHarnessContextProvider()
    provider.registerAgent(
      HarnessAgentDefinition(
        identity: HarnessAgentIdentity(name: "worker", source: .user),
        instructions: "work"))
    let hub = try Support.awaitMain {
      try await registry.openNew(
        Support.makeOptions(cwd: TestScratch.caseDir.path, contextProvider: provider))
    }

    let body = HarnessTabBody(
      conversationId: try XCTUnwrap(UUID(uuidString: hub.conversationId)),
      cwd: TestScratch.caseDir.path, hostView: HarnessTabHostView(), binding: .fresh())
    defer { body.detachForClose() }
    body.attachHub(hub)

    let call = try Support.toolLine("Agent", ["agent": "worker", "prompt": "!permission pre-hold"])
    hub.submitHuman(call)
    let inq = try Support.waitForPermission(in: hub, title: "pre-hold")
    pumpMain(until: { body.projectedStatus?.state == "waiting" }, "waiting 投影")

    body.requestFocusInquiry(preferredSessionId: inq.sessionId)
    XCTAssertEqual(body.pendingFocusInquirySessionId, inq.sessionId)

    let model = HarnessStreamModel(body: body)
    XCTAssertNil(body.pendingFocusInquirySessionId, "モデル初期化時に事前保留が消費される")
    XCTAssertEqual(model.activeDisplayedSessionId, inq.sessionId)
    let firstToken = try XCTUnwrap(model.inquiryFocusRequest)
    XCTAssertEqual(firstToken.sessionId, inq.sessionId)

    model.handleFocusInquiry(sessionId: inq.sessionId)
    let secondToken = try XCTUnwrap(model.inquiryFocusRequest)
    XCTAssertGreaterThan(secondToken.serial, firstToken.serial, "再通知で serial が単調増加する")
  }

  private func makeMultiSessionTurnModel() -> HarnessStreamModel {
    let sessions = [
      HarnessStreamSessionSummary(
        id: "s1", seq: 1, kind: .claude, parentId: nil, agent: nil, agentSource: nil,
        model: "claude-opus-4-6", state: .working),
      HarnessStreamSessionSummary(
        id: "s2", seq: 2, kind: .codex, parentId: "s1", agent: "plan", agentSource: .repository,
        model: "gpt-5.4-codex", state: .working),
      HarnessStreamSessionSummary(
        id: "s6", seq: 3, kind: .agy, parentId: "s2", agent: "spec-check", agentSource: .user,
        model: "gemini-3-pro", state: .done),
    ]
    let rootEntries: [HarnessEntry] = [
      .delivered(items: [HarnessDeliveredItem(kind: .fromParent, summary: "非起点", shown: "x")]),
      .delivered(items: [HarnessDeliveredItem(kind: .human, summary: "t0", shown: "最初の質問")]),
      .message(text: "回答 0"),
      .delivered(items: [HarnessDeliveredItem(kind: .skill, summary: "/ship", shown: "/ship 実装")]),
      .thought(text: "思考 1"),
      .message(text: "回答 1"),
    ]
    let childEntries: [HarnessEntry] = [
      .delivered(items: [HarnessDeliveredItem(kind: .human, summary: "非起点", shown: "x")]),
      .delivered(items: [HarnessDeliveredItem(kind: .fromParent, summary: "p0", shown: "依頼 0")]),
      .message(text: "子回答 0"),
      .delivered(items: [HarnessDeliveredItem(kind: .fromParent, summary: "p1", shown: "依頼 1")]),
      .message(text: "子回答 1"),
    ]
    return HarnessStreamModel.preview(
      screenMode: .stream(banner: nil),
      sessions: sessions,
      entriesBySession: ["s1": rootEntries, "s2": childEntries, "s6": childEntries]
    )
  }
}
