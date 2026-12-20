import AppKit
import Foundation
import Observation
import SwiftUI
import XCTest

@testable import Orbe

/// `HarnessStreamModel` の単一表示列（`displayedItems`）が完了済み作業グループ専用であり、
/// 進行中ツール／思考チャンク更新で表示列やスクロール要求を再評価しないこと、確定追記をまたいで
/// グループ ID・ステップ ID・手動展開を保つこと、下端追従が末尾固定アンカーへ向かうことを守る。
extension HarnessStreamWorkGroupTests {
  /// 確定済みステップ追記 → 自動許可割り込み → 2 件目確定 → 遅延差分統合をまたいでも、
  /// グループ ID・ステップ ID・手動展開が維持される。進行中ツールだけの間は作業グループを作らない。
  func testCommittedGroupKeepsIdsAndExpansionAcrossCommitsAndLateToolContent() throws {
    let model = makeModel(
      entries: [human("依頼")],
      pending: [.tool(tool("t1", kind: "edit", status: .inProgress))])
    XCTAssertEqual(model.displayedItems.map(\.id), ["c-0-0"], "進行中ツールだけでは作業グループを出さない")

    advance(
      model, entries: [human("依頼"), .tool(tool("t1", kind: "edit"))],
      pending: [.tool(tool("t2", kind: "execute", status: .inProgress))])
    try assertGroup(model, id: "wg-1", stepIds: ["wg-1-tool-t1"])
    model.toggleLogExpanded("wg-1")

    advance(
      model,
      entries: [
        human("依頼"), .tool(tool("t1", kind: "edit")), .autoApproved(title: "Bash swift build"),
      ],
      pending: [.tool(tool("t2", kind: "execute", status: .inProgress))])
    try assertGroup(model, id: "wg-1", stepIds: ["wg-1-tool-t1", "wg-1-c-2"])

    advance(
      model,
      entries: [
        human("依頼"), .tool(tool("t1", kind: "edit")), .autoApproved(title: "Bash swift build"),
        .tool(tool("t2", kind: "execute", output: "ok")),
        .toolContent(
          id: "t1", title: "t1.swift",
          content: [.diff(path: "Sources/t1.swift", oldText: "a\n", newText: "b\n")]),
      ],
      pending: [])
    let settled = try assertGroup(
      model, id: "wg-1", stepIds: ["wg-1-tool-t1", "wg-1-c-2", "wg-1-tool-t2"])
    XCTAssertEqual(
      settled.totalDiffStats, HarnessDiffStats(added: 1, removed: 1), "遅延差分が同じステップへ統合される")
    XCTAssertTrue(model.isLogExpanded("wg-1"), "確定をまたいでも手動展開が閉じない")
  }

  /// 実エンジンの通知順（確定追記 → 進行中変更）で並列ツールが逆順に確定しても、どの通知の時点でも
  /// 同じステップを二重に数えず、確定完了した順のステップ ID で 1 グループにまとまり手動展開も保たれる。
  func testParallelToolsCommittingInReverseOrderNeverDoubleCountSteps() throws {
    let transcript = HarnessTranscript(restored: [human("依頼")])
    let model = makeModel(entries: transcript.committed, pending: transcript.pending)
    for id in ["ta", "tb"] {
      drive(
        model, transcript, transcript.apply(.toolCall(call(id)), kind: .claude, excludedTools: []))
    }
    XCTAssertTrue(model.displayedItems.workGroups.isEmpty, "実行中ツールは作業グループへ出さない")

    drive(
      model, transcript,
      transcript.apply(
        .toolCallUpdate(call("tb", status: .completed)), kind: .claude, excludedTools: []))
    try assertGroup(model, id: "wg-1", stepIds: ["wg-1-tool-tb"])
    model.toggleLogExpanded("wg-1")

    drive(
      model, transcript,
      transcript.apply(
        .toolCallUpdate(call("ta", status: .completed)), kind: .claude, excludedTools: []))
    try assertGroup(model, id: "wg-1", stepIds: ["wg-1-tool-tb", "wg-1-tool-ta"])
    XCTAssertTrue(model.isLogExpanded("wg-1"), "後続ツールの確定をまたいでも手動展開が閉じない")
  }

  /// 進行中のツール出力や思考チャンクの更新だけでは `displayedItems` も `sessionStates`（スクロール要求）も
  /// 更新されず、ストリーム本体の不要な再評価が起きない。
  func testPendingToolAndThoughtChunksDoNotRebuildDisplayedItemsOrScrollRequest() {
    let model = makeModel(
      entries: [human("依頼"), .tool(tool("t1", kind: "read", output: "ok"))],
      pending: [.tool(tool("t2", kind: "execute", status: .inProgress, output: "line 1"))])
    model.sessionStates["s1"]?.scrollRequest = nil

    let itemsChanged = LockedBox(false)
    let statesChanged = LockedBox(false)
    withObservationTracking {
      _ = model.displayedItems
    } onChange: {
      itemsChanged.set(true)
    }
    withObservationTracking {
      _ = model.sessionStates
    } onChange: {
      statesChanged.set(true)
    }

    setSource(
      model,
      entries: [human("依頼"), .tool(tool("t1", kind: "read", output: "ok"))],
      pending: [
        .thought(text: "思考追記"),
        .tool(tool("t2", kind: "execute", status: .inProgress, output: "line 1\nline 2")),
      ])
    model.handleBodyChange(.hubEvent(.pendingChanged(sessionId: "s1")))

    XCTAssertFalse(itemsChanged.get(), "進行中ツール／思考チャンクで displayedItems を再代入しない")
    XCTAssertFalse(statesChanged.get(), "進行中ツール／思考チャンクで sessionStates（スクロール要求）を書き換えない")
    XCTAssertNil(model.sessionStates["s1"]?.scrollRequest)
  }

  /// ツール・思考のみの進行中出力で生の `pending` が空↔非空に反転したとき、`displayedItems` と
  /// `sessionStates` を更新しないまま `turnSpine` の最終ターン稼働状態だけ同期することを守る。
  func testPendingEmptyFlipSyncsTurnSpineWithoutRebuildingDisplayedItems() {
    let idleSession = HarnessStreamSessionSummary(
      id: "s1", seq: 1, kind: .claude, parentId: nil, role: nil, roleSource: nil,
      model: "claude-opus-4-6", state: .idle, isConnected: true)
    let entries: [HarnessEntry] = [
      human("1 ターン目"), .message(text: "回答"), human("2 ターン目"),
    ]
    let model = HarnessStreamModel.preview(
      screenMode: .stream(banner: nil), sessions: [idleSession],
      entriesBySession: ["s1": entries], pendingBySession: [:])
    model.sessionStates["s1"]?.scrollRequest = nil
    XCTAssertEqual(model.turnSpine.items.last?.status, .normal, "前提: pending 空かつ idle なら通常状態")

    let itemsChanged = LockedBox(false)
    let statesChanged = LockedBox(false)
    withObservationTracking {
      _ = model.displayedItems
    } onChange: {
      itemsChanged.set(true)
    }
    withObservationTracking {
      _ = model.sessionStates
    } onChange: {
      statesChanged.set(true)
    }

    model.previewSource = HarnessStreamModel.PreviewSource(
      screenMode: .stream(banner: nil), cwd: "/Users/demo/orbe", sessions: [idleSession],
      entriesBySession: ["s1": entries],
      pendingBySession: ["s1": [.tool(tool("t-live", kind: "read", status: .inProgress))]],
      activeGroupsByParent: [:], inquiries: [], waitsBySession: [:])
    model.handleBodyChange(.hubEvent(.pendingChanged(sessionId: "s1")))

    XCTAssertFalse(itemsChanged.get(), "進行中ツール出現だけでは displayedItems を再構築しない")
    XCTAssertFalse(statesChanged.get(), "進行中ツール出現だけではスクロール要求を出さない")
    XCTAssertEqual(
      model.turnSpine.items.last?.status, .running(.running),
      "生の pending 空→非空の反転で発言ジャンプバーの最終ターンが稼働中へ同期する")

    model.previewSource = HarnessStreamModel.PreviewSource(
      screenMode: .stream(banner: nil), cwd: "/Users/demo/orbe", sessions: [idleSession],
      entriesBySession: ["s1": entries], pendingBySession: [:],
      activeGroupsByParent: [:], inquiries: [], waitsBySession: [:])
    model.handleBodyChange(.hubEvent(.pendingChanged(sessionId: "s1")))
    XCTAssertEqual(
      model.turnSpine.items.last?.status, .normal,
      "生の pending 非空→空の反転で発言ジャンプバーの最終ターンが通常へ戻る")
  }

  /// 進行中の末尾アイテムが可視でも、ターンジャンプは確定最終ターンの先頭を基準に移動する。
  func testTurnJumpFromRunningTailTargetsCurrentTurnStart() throws {
    let model = makeModel(
      entries: [
        human("1 ターン目"), .message(text: "回答"), human("2 ターン目"),
        .tool(tool("t1", kind: "read", output: "x")),
      ],
      pending: [.tool(tool("t2", kind: "read", status: .inProgress)), .message(text: "途中")])
    XCTAssertEqual(model.displayedTurnAnchorIDs, ["c-0-0", "c-2-0"])
    XCTAssertEqual(
      model.displayedItems.map(\.id), ["c-0-0", "c-1", "c-2-0", "wg-3", "p-message-0"])
    XCTAssertEqual(model.displayedItems.suffix(2).map(\.turnIndex), [1, 1])

    model.updateItemVisibility(itemId: "p-message-0", isVisible: true, in: "s1")
    model.jumpTurn(.previous)
    XCTAssertEqual(
      model.sessionStates["s1"]?.scrollRequest?.targetId, "c-2-0", "進行中末尾から現在ターンの先頭へ戻る")
    model.jumpTurn(.previous)
    XCTAssertEqual(model.sessionStates["s1"]?.scrollRequest?.targetId, "c-0-0")
  }

  /// ターンジャンプは最上可視アイテムを表示列の ID で照合し、表示列を作り直した後もそのアイテムの所属ターンを基準にする。
  func testTurnJumpResolvesTopVisibleItemByIdAcrossRebuild() throws {
    let entries: [HarnessEntry] = [
      human("1 ターン目"), .message(text: "回答 1"), human("2 ターン目"), .message(text: "回答 2"),
      human("3 ターン目"), .tool(tool("t1", kind: "read", output: "x")),
    ]
    let model = makeModel(
      entries: entries, pending: [.tool(tool("t2", kind: "read", status: .inProgress))])
    model.updateItemVisibility(itemId: "c-3", isVisible: true, in: "s1")
    model.updateItemVisibility(itemId: "c-4-0", isVisible: true, in: "s1")

    setSource(
      model, entries: entries,
      pending: [.tool(tool("t2", kind: "read", status: .inProgress)), .message(text: "途中")])
    model.handleBodyChange(.hubEvent(.pendingChanged(sessionId: "s1")))
    model.jumpTurn(.previous)

    XCTAssertEqual(
      model.sessionStates["s1"]?.scrollRequest?.targetId, "c-2-0", "2 ターン目の途中から、その先頭へ戻る")
  }

  /// 下端ピン中の進行中回答の伸長は、末尾固定アンカー（`bottomAnchorId`）へ追従する。
  func testPinnedStreamFollowsBottomAnchorOnStreamingMessageUpdate() throws {
    let model = makeModel(
      entries: [human("依頼")], pending: [.tool(tool("t1", kind: "read", status: .inProgress))])

    setSource(
      model, entries: [human("依頼")],
      pending: [.tool(tool("t1", kind: "read", status: .inProgress)), .message(text: "途中")])
    model.handleBodyChange(.hubEvent(.pendingChanged(sessionId: "s1")))

    let request = try XCTUnwrap(model.sessionStates["s1"]?.scrollRequest)
    XCTAssertEqual(request.targetId, HarnessSessionStreamView.bottomAnchorId)
    XCTAssertEqual(request.anchor, .bottom)
    XCTAssertFalse(request.animated)
  }

  /// 実 `HarnessWorkGroupRowView` で、見出し詳細へ委譲先ロール一覧が並び、展開ステップ行へ短縮モデル名と
  /// `開く ›` ボタンが描画され、ステップ行の開閉トグルと `開く ›` の子遷移が干渉せず独立動作することを守る。
  func testWorkGroupRowViewShowsDelegatedRolesHeaderAndExpandedStepModelAndOpenButton() throws {
    enableSwiftUIAccessibility()
    let group = try unwrapWorkGroup(
      mapCommitted([
        agentStarted(child: "s2", role: "plan"),
        agentStarted(child: "s3", role: "reviewer"),
      ]).first)
    var toggledIds: [String] = []
    var openedIds: [String] = []
    let window = OrbeWindowFake(
      contentRect: NSRect(x: 0, y: 0, width: 640, height: 280),
      styleMask: [.borderless], backing: .buffered, defer: false)
    let hosting = NSHostingView(
      rootView: HarnessWorkGroupRowView(
        group: group,
        isLogExpanded: { $0 == group.id },
        onToggle: { toggledIds.append($0) },
        onOpenSession: { openedIds.append($0) }
      )
      .frame(width: 640)
      .environment(\.localization, LocalizationStore(language: .ja))
      .environment(\.chromeFontResolver, ChromeFontResolver()))
    window.contentView = hosting
    defer { window.contentView = nil }

    let buttons = try accessibilityNodes(in: window).filter { $0.role == .button }
    let buttonLabels = buttons.map {
      [$0.label, $0.title].compactMap { $0 }.joined(separator: " ")
    }
    XCTAssertTrue(
      buttonLabels.contains { $0.contains("plan, reviewer") },
      "まとめ行見出しに初出順の委譲ロール一覧を併記する: \(buttonLabels)")
    XCTAssertTrue(
      buttonLabels.contains { $0.contains("plan") && $0.contains("gpt-5.4-codex") },
      "展開ステップ行に役割名と短縮モデル名を表示する: \(buttonLabels)")

    let openTitle = L10n.string(.harnessActionOpenSession, .ja)
    let openButtons = buttons.filter {
      [$0.label, $0.title].compactMap { $0 }.joined(separator: " ") == openTitle
    }
    XCTAssertEqual(openButtons.count, 2, "2 件の委譲ステップそれぞれへ独立した『開く』ボタンを置く")
    XCTAssertTrue(openButtons[0].performPress())
    XCTAssertEqual(openedIds, ["s2"], "『開く』ボタンは子セッション遷移のみ発火する")
    XCTAssertTrue(toggledIds.isEmpty, "『開く』ボタン押下はステップ行の開閉トグルと干渉しない")

    let stepButton = try XCTUnwrap(
      buttons.first {
        let text = [$0.label, $0.title].compactMap { $0 }.joined(separator: " ")
        return text.contains("reviewer") && text.contains("gpt-5.4-codex")
      }, "展開ステップ行の本体トグルボタンが存在する")
    XCTAssertTrue(stepButton.performPress())
    XCTAssertEqual(toggledIds, [group.steps[1].id], "ステップ行本体クリックで第 2 段開閉が発火する")
    XCTAssertEqual(openedIds, ["s2"], "ステップ行本体クリックは子セッション遷移へ干渉しない")
  }

  private func makeModel(
    entries: [HarnessEntry], pending: [HarnessPendingEntry]
  ) -> HarnessStreamModel {
    HarnessStreamModel.preview(
      screenMode: .stream(banner: nil), sessions: [session()],
      entriesBySession: ["s1": entries], pendingBySession: ["s1": pending])
  }

  /// 実エンジンと同じ順序（確定追記 → 進行中変更）で 2 段通知する。
  private func advance(
    _ model: HarnessStreamModel, entries: [HarnessEntry], pending: [HarnessPendingEntry]
  ) {
    setSource(model, entries: entries, pending: pending)
    model.handleBodyChange(.hubEvent(.entriesAppended(sessionId: "s1", entries: [])))
    let itemsAfterAppend = model.displayedItems
    model.handleBodyChange(.hubEvent(.pendingChanged(sessionId: "s1")))
    XCTAssertEqual(
      model.displayedItems, itemsAfterAppend, "確定追記の時点で進行中も同期済みで、後段の通知では変わらない")
  }

  /// 本物の `HarnessTranscript` の 1 更新を、ハブと同じ 2 段（確定追記 → 進行中変更）で通知し、
  /// どの通知の時点でもツールステップが二重に数えられていないことを確かめる。
  private func drive(
    _ model: HarnessStreamModel, _ transcript: HarnessTranscript,
    _ effect: HarnessTranscript.Effect, file: StaticString = #filePath, line: UInt = #line
  ) {
    setSource(model, entries: transcript.committed, pending: transcript.pending)
    var events: [HarnessHubEvent] = []
    if !effect.appended.isEmpty {
      events.append(.entriesAppended(sessionId: "s1", entries: effect.appended))
    }
    if effect.pendingChanged { events.append(.pendingChanged(sessionId: "s1")) }
    for event in events {
      model.handleBodyChange(.hubEvent(event))
      let stepIds = model.displayedItems.workGroups.flatMap(\.steps).map(\.id)
      XCTAssertEqual(
        stepIds.count, Set(stepIds.map { $0.split(separator: "#")[0] }).count,
        "\(event) の時点で同じツールを二重に数えない: \(stepIds)", file: file, line: line)
    }
  }

  private func call(
    _ id: String, status: HarnessACPToolStatus = .inProgress
  ) -> HarnessACPToolCallInfo {
    HarnessACPToolCallInfo(
      toolCallId: id, title: "\(id).swift", name: nil, kind: "read", status: status,
      content: nil, rawInput: nil, meta: nil)
  }

  private func setSource(
    _ model: HarnessStreamModel, entries: [HarnessEntry], pending: [HarnessPendingEntry]
  ) {
    model.previewSource = HarnessStreamModel.PreviewSource(
      screenMode: .stream(banner: nil), cwd: "/Users/demo/orbe", sessions: [session()],
      entriesBySession: ["s1": entries], pendingBySession: ["s1": pending],
      activeGroupsByParent: [:], inquiries: [], waitsBySession: [:])
  }

  private func session() -> HarnessStreamSessionSummary {
    HarnessStreamSessionSummary(
      id: "s1", seq: 1, kind: .claude, parentId: nil, role: nil, roleSource: nil,
      model: "claude-opus-4-6", state: .working, isConnected: true)
  }

  @discardableResult
  private func assertGroup(
    _ model: HarnessStreamModel, id: String, stepIds: [String],
    file: StaticString = #filePath, line: UInt = #line
  ) throws -> HarnessWorkGroup {
    XCTAssertEqual(
      model.displayedItems.workGroups.map(\.id), [id], "作業グループは 1 本のまま", file: file, line: line)
    let group = try unwrapWorkGroup(model.displayedItems.last, file: file, line: line)
    XCTAssertEqual(group.id, id, file: file, line: line)
    XCTAssertEqual(group.steps.map(\.id), stepIds, file: file, line: line)
    return group
  }
}
