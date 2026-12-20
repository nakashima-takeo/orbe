import AppKit
import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// ターンジャンプ（`HarnessTurnNavigator` とモデル統合）、個別／`⌃O` 一括ログ開閉、
/// 子・孫パンくず階層、背面タブ事前保留 Attention 消費、および `HarnessStreamKeyAction` /
/// `OrbeWindow.sendEvent` の排他キー配送・非奪取焦点復帰を守る。
///
/// 壊れると何が起きるか。`⌥↑`/`⌥↓` が手動スクロール後やターン途中で逆行・無反応になる。
/// 個別展開が別セッションへ漏れたり `⌃O` でリセットされなかったりする。孫セッションのパンくずや
/// 背面タブの問い合わせジャンプが破綻する。IME 変換中にショートカットが誤発火し、パレット開放や
/// 内部部品クリックの直後に焦点が奪い戻される。
@MainActor
final class HarnessStreamNavigationAndKeyTests: OrbeTestCase {
  typealias Support = HarnessEngineTestSupport

  override func setUpWithError() throws {
    try super.setUpWithError()
    AppStatePersistence.save(
      AppStateFile(cachedShellPath: "/usr/bin:/bin", preferredLanguage: "ja"))
  }

  /// `HarnessTurnNavigator.nextTarget` の全境界（0 ターン・ターン前項目上・起点上・ターン途中・
  /// 連続打鍵クランプ・未描画フォールバック）を守る。
  func testTurnNavigatorCoversZeroTurnsPreTurnItemAnchorMidTurnRapidClampAndUnrendered() {
    XCTAssertNil(
      HarnessTurnNavigator.nextTarget(
        direction: .previous, turnAnchorIDs: [], topVisibleItem: nil, lastJumpedIndex: nil))
    XCTAssertNil(
      HarnessTurnNavigator.nextTarget(
        direction: .next, turnAnchorIDs: [], topVisibleItem: nil, lastJumpedIndex: nil))

    let anchors = ["t0", "t1", "t2"]

    // ターン前項目上（turnIndex == nil）は前後とも先頭ターン 0 へ着地。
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

    // ターン起点上（isTurnAnchor == true）は前後 ±1 と端クランプ。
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

    // ターン途中（isTurnAnchor == false）は .previous で現ターン先頭へ戻る。
    let midTurn1 = HarnessTurnNavigator.VisibleItem(turnIndex: 1, isTurnAnchor: false)
    XCTAssertEqual(
      HarnessTurnNavigator.nextTarget(
        direction: .previous, turnAnchorIDs: anchors, topVisibleItem: midTurn1, lastJumpedIndex: nil
      ), .init(index: 1, id: "t1"))
    XCTAssertEqual(
      HarnessTurnNavigator.nextTarget(
        direction: .next, turnAnchorIDs: anchors, topVisibleItem: midTurn1, lastJumpedIndex: nil),
      .init(index: 2, id: "t2"))

    // 連続打鍵（lastJumpedIndex 有効）は可視位置に依らず ±1 クランプ、未描画時は prev=末尾 / next=先頭。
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

  /// 親（`.human`/`.skill`）と子（`.fromParent`）でターン起点が切り替わり、連続打鍵クランプ・
  /// 手動スクロール（`.interacting`）解除・セッション切替時の独立状態保持が機能する。
  func testTurnAnchorsFollowParentVsChildRoleAndManualScrollClearsRapidCursor() throws {
    let model = makeMultiSessionTurnModel()

    // 親 s1 は .human と .skill のみターン起点（.fromParent は非起点）。
    XCTAssertEqual(model.displayedTurnAnchorIDs.count, 2, "親 s1 のターン起点は human + skill の 2 件")
    let turn1BodyId = try XCTUnwrap(
      model.displayedItems.first { $0.turnIndex == 1 && !$0.isTurnAnchor }?.id)
    model.updateItemVisibility(itemId: turn1BodyId, isVisible: true, in: "s1")

    // 連打: 途中から .previous → ターン 1 先頭、続けて .previous → ターン 0 先頭、さらに .previous → 0 クランプ。
    model.jumpTurn(.previous)
    XCTAssertEqual(
      model.sessionStates["s1"]?.scrollRequest?.targetId, model.displayedTurnAnchorIDs[1])
    model.jumpTurn(.previous)
    XCTAssertEqual(
      model.sessionStates["s1"]?.scrollRequest?.targetId, model.displayedTurnAnchorIDs[0])
    model.jumpTurn(.previous)
    XCTAssertEqual(
      model.sessionStates["s1"]?.scrollRequest?.targetId, model.displayedTurnAnchorIDs[0])

    // 手動スクロール解除（.interacting）で連打カーソルが消え、再び可視位置（ターン 1 途中）基準に戻る。
    model.markUserScrollStarted(in: "s1")
    model.jumpTurn(.previous)
    XCTAssertEqual(
      model.sessionStates["s1"]?.scrollRequest?.targetId, model.displayedTurnAnchorIDs[1],
      "手動スクロール後は lastJumpedTurnIndex が解除され可視ターン 1 の先頭へ戻る")

    // 子 s2 は .fromParent のみターン起点（.human は非起点）。s1 の可視集合も独立保持される。
    model.inspectSession("s2")
    XCTAssertEqual(model.displayedTurnAnchorIDs.count, 2, "子 s2 のターン起点は fromParent の 2 件")
    XCTAssertEqual(
      model.scrollTracker(for: "s1").visibleItemIDs, [turn1BodyId],
      "セッション切替後も親 s1 の可視追跡状態が独立保持される")
  }

  /// 個別ログ開閉上書きと `⌃O` 全一括切替・子/孫 3 段パンくず（休止表示・消滅時親復帰）・
  /// 背面タブ事前保留 Attention トークンの初期化時消費を守る。
  func testLogExpandOverridesToggleExpandAllBreadcrumbsAndPendingFocusInquiryConsumption() throws {
    let model = makeMultiSessionTurnModel()
    model.toggleLogExpanded("log-a", in: "s1")
    XCTAssertTrue(model.isLogExpanded("log-a", in: "s1"))
    XCTAssertFalse(model.isLogExpanded("log-a", in: "s2"), "個別展開は他セッションへ漏れない")

    // ⌃O 一括展開で個別上書きがリセットされ、その後の個別クリックは新基準に対する上書きになる。
    model.toggleExpandAllLogs()
    XCTAssertTrue(model.expandAllLogs)
    XCTAssertTrue(model.isLogExpanded("log-b", in: "s2"))
    model.toggleLogExpanded("log-a", in: "s1")
    XCTAssertFalse(model.isLogExpanded("log-a", in: "s1"))
    model.toggleExpandAllLogs()
    XCTAssertFalse(model.expandAllLogs)
    XCTAssertFalse(model.isLogExpanded("log-a", in: "s1"))

    // statePanel 中は toggleExpandAllLogs が no-op。
    let panelModel = HarnessStreamModel.preview(screenMode: .statePanel(.dormant))
    panelModel.toggleExpandAllLogs()
    XCTAssertFalse(panelModel.expandAllLogs, "状態パネル表示中は ⌃O で展開状態を変えない")

    // パンくず: 親は空、子は 2 段、孫は 3 段（休止中表示付き）、未知 ID 無視、消滅時は親復帰。
    XCTAssertTrue(model.breadcrumbs.isEmpty, "親 s1 閲覧時はパンくず非表示")
    model.inspectSession("s999")
    XCTAssertNil(model.inspectedSessionId, "未知セッション ID は無視する")
    model.inspectSession("s6")
    XCTAssertEqual(model.breadcrumbs.map(\.id), ["s1", "s2", "s6"])
    XCTAssertEqual(model.breadcrumbs.map(\.targetSessionId), [nil, "s2", "s6"])
    XCTAssertEqual(model.breadcrumbs.map(\.isCurrent), [false, false, true])
    XCTAssertEqual(model.breadcrumbs.last?.isSuspended, true, "切断済みの孫は休止表示になる")

    // 閲覧中セッション s6 が消滅した .sessionsChanged で親 s1 へ復帰し、進行中出力・カーソル・スクロール要求も更新する。
    model.previewSource = HarnessStreamModel.PreviewSource(
      screenMode: .stream(banner: nil), cwd: "/Users/demo/orbe",
      sessions: model.sessions.filter { $0.id != "s6" },
      entriesBySession: model.previewSource?.entriesBySession ?? [:],
      pendingBySession: ["s1": [.message(text: "親の進行中出力")]],
      activeGroupsByParent: [:], inquiries: [], waitsBySession: [:]
    )
    model.scrollTracker(for: "s1").lastJumpedTurnIndex = 0
    model.requestScroll(to: "stale-anchor", anchor: .top, animated: true, in: "s1")
    model.sessions = model.sessions.filter { $0.id != "s6" }
    model.handleBodyChange(.hubEvent(.sessionsChanged))
    XCTAssertNil(model.inspectedSessionId, "閲覧中セッション消滅時は親 s1 へ戻る")
    XCTAssertNil(model.scrollTracker(for: "s1").lastJumpedTurnIndex, "親復帰時にターンカーソルをクリアする")
    XCTAssertNil(model.sessionStates["s1"]?.scrollRequest, "親復帰時に旧スクロール要求をクリアする")
    if case .assistantMessage(let blocks)? = model.displayedItems.first(where: {
      $0.id == "p-message-0"
    })?.kind {
      XCTAssertEqual(blocks.first?.text.string, "親の進行中出力", "親復帰時に親の進行中出力を再構築する")
    } else {
      XCTFail("親復帰後に親 s1 の進行中出力が表示されるべき")
    }

    try verifyPendingFocusInquiryConsumedOnModelInit()
  }

  /// パンくずの祖先ノードも閲覧中ノードと同じ休止定義で `isSuspended` を持ち、休止中の親・中間親だけが
  /// 休止になり、作業中・接続中の祖先は休止にならない。
  func testBreadcrumbAncestorsKeepSuspendedAxis() {
    func session(
      _ id: String, seq: Int, parentId: String?, state: HarnessSessionState, isConnected: Bool
    ) -> HarnessStreamSessionSummary {
      HarnessStreamSessionSummary(
        id: id, seq: seq, kind: .claude, parentId: parentId, role: nil, roleSource: nil,
        model: nil, state: state, isConnected: isConnected)
    }
    let model = HarnessStreamModel.preview(
      screenMode: .stream(banner: nil),
      sessions: [
        session("s1", seq: 1, parentId: nil, state: .idle, isConnected: false),
        session("s2", seq: 2, parentId: "s1", state: .working, isConnected: true),
        session("s3", seq: 3, parentId: "s2", state: .idle, isConnected: false),
        session("s4", seq: 4, parentId: "s3", state: .connecting, isConnected: false),
        session("s5", seq: 5, parentId: "s4", state: .working, isConnected: true),
      ]
    )
    model.inspectSession("s5")
    XCTAssertEqual(model.breadcrumbs.map(\.id), ["s1", "s2", "s3", "s4", "s5"])
    XCTAssertEqual(model.breadcrumbs.map(\.isCurrent), [false, false, false, false, true])
    XCTAssertEqual(
      model.breadcrumbs.map(\.isSuspended), [true, false, true, false, false],
      "休止中の親・中間親だけが休止になり、作業中・接続中の祖先と閲覧中ノードは休止にならない")
  }

  /// `HarnessStreamKeyAction` は `keyEquivalent`（`⌘⌥↑↓`）と `localKeyDown`（`⌥↑↓`・`⌃O`）を排他分離し、
  /// 余分な修飾キー付き入力をすべて拒否する。
  func testKeyActionSeparatesKeyEquivalentFromLocalKeyDownAndRejectsExtraModifiers() {
    let up = String(UnicodeScalar(NSEvent.SpecialKey.upArrow.rawValue)!)
    let down = String(UnicodeScalar(NSEvent.SpecialKey.downArrow.rawValue)!)

    let optUp = NSEvent.key(up, .option)
    let optDown = NSEvent.key(down, .option)
    let ctrlO = NSEvent.key("o", .control)
    let cmdOptUp = NSEvent.key(up, [.command, .option])
    let cmdOptDown = NSEvent.key(down, [.command, .option])

    XCTAssertEqual(HarnessStreamKeyAction.localKeyDown(for: optUp), .jumpPreviousTurn)
    XCTAssertEqual(HarnessStreamKeyAction.localKeyDown(for: optDown), .jumpNextTurn)
    XCTAssertEqual(HarnessStreamKeyAction.localKeyDown(for: ctrlO), .toggleExpandAllLogs)
    XCTAssertNil(HarnessStreamKeyAction.keyEquivalent(for: optUp), "⌥↑ は keyEquivalent で処理しない")
    XCTAssertNil(HarnessStreamKeyAction.keyEquivalent(for: optDown), "⌥↓ は keyEquivalent で処理しない")
    XCTAssertNil(HarnessStreamKeyAction.keyEquivalent(for: ctrlO), "⌃O は keyEquivalent で処理しない")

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
    ] {
      XCTAssertNil(HarnessStreamKeyAction.action(for: rejected), "余分または不一致の修飾キーは発火しない")
    }
  }

  // MARK: - Helpers

  private func verifyPendingFocusInquiryConsumedOnModelInit() throws {
    let registry = HarnessHubRegistry()
    defer { Support.shutdownAll(registry) }
    let provider = StubHarnessContextProvider()
    provider.registerRole(
      HarnessRoleDefinition(
        identity: HarnessRoleIdentity(name: "worker", source: .user),
        prompt: "work", allowedSkills: [], allowedRoles: []))
    let hub = try Support.awaitMain {
      try await registry.openNew(
        Support.makeOptions(cwd: TestScratch.caseDir.path, contextProvider: provider))
    }

    let body = HarnessTabBody(
      conversationId: try XCTUnwrap(UUID(uuidString: hub.conversationId)),
      cwd: TestScratch.caseDir.path, hostView: HarnessTabHostView(), binding: .fresh())
    defer { body.detachForClose() }
    body.attachHub(hub)

    let call = try Support.toolLine("Agent", ["role": "worker", "prompt": "!permission pre-hold"])
    hub.submitHuman(call)
    let inq = try Support.waitForPermission(in: hub, title: "pre-hold")
    pumpMain(until: { body.projectedStatus?.state == "waiting" }, "waiting 投影")

    // onFocusInquiry 未接続の状態で事前保留を積んでからモデルを初期化する。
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
        id: "s1", seq: 1, kind: .claude, parentId: nil, role: nil, roleSource: nil,
        model: "claude-opus-4-6", state: .working, isConnected: true),
      HarnessStreamSessionSummary(
        id: "s2", seq: 2, kind: .codex, parentId: "s1", role: "plan", roleSource: .repository,
        model: "gpt-5.4-codex", state: .working, isConnected: true),
      HarnessStreamSessionSummary(
        id: "s6", seq: 3, kind: .agy, parentId: "s2", role: "spec-check", roleSource: .user,
        model: "gemini-3-pro", state: .done, isConnected: false),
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

  /// パンくずは 4 ノード以上のときだけ途中の祖先を畳め、先頭・直前の親・現在ノードを残す形と、直前の親も畳む形を持つ。
  func testBreadcrumbCollapseKeepsHeadParentAndCurrent() throws {
    func crumbs(_ count: Int) -> [HarnessBreadcrumbCrumb] {
      (1...count).map { seq in
        HarnessBreadcrumbCrumb(
          id: "s\(seq)", targetSessionId: seq == 1 ? nil : "s\(seq)", label: .raw("s\(seq)"),
          modelPair: nil, state: .idle, isSuspended: false, isCurrent: seq == count)
      }
    }
    XCTAssertNil(HarnessBreadcrumbBar.collapse(crumbs(3), keepsParent: true), "3 ノードは畳まない")

    let withParent = try XCTUnwrap(HarnessBreadcrumbBar.collapse(crumbs(5), keepsParent: true))
    XCTAssertEqual(withParent.head.id, "s1")
    XCTAssertEqual(withParent.hidden.map(\.id), ["s2", "s3"])
    XCTAssertEqual(withParent.tail.map(\.id), ["s4", "s5"])
    XCTAssertEqual(withParent.tail.last?.isCurrent, true)

    let headOnly = try XCTUnwrap(HarnessBreadcrumbBar.collapse(crumbs(5), keepsParent: false))
    XCTAssertEqual(headOnly.hidden.map(\.id), ["s2", "s3", "s4"])
    XCTAssertEqual(headOnly.tail.map(\.id), ["s5"])
  }
}
