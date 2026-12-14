import AppKit
import XCTest

@testable import Orbe

/// worktree パレットに渡すタブ占有（`TabOccupancy`）が全 workspace × 全タブ（休眠 workspace も含む）
/// から組まれることを固定する。占有は「そのパスをタブが開いている worktree は消せない」の判定材料で、
/// 前面 workspace だけを見ると背景で開いたままの worktree を掃除できてしまう。どのタブがアクティブかは Branches の
/// 一覧の「現在」の材料で、取り違えると別の worktree に「現在」が付く。
///
/// 重要: 実 NSWindow に SurfaceView を接続するため **libghostty ランタイムを起動する**（GhosttyKit 必須）。
final class WorktreePaletteOccupancyWiringTests: OrbeTestCase {

  /// 前面 workspace（素のタブ 1 枚）と、休眠 workspace（agent 付きタブ 1 枚）で起動する。
  private func restore() throws -> WindowController {
    let file = WorkspacesFile(
      version: WorkspacePersistence.version, activeWorkspace: 0,
      workspaces: [
        WorkspaceState(
          name: "main", rootPath: "/tmp", activeTab: 0,
          tabs: [TabState(cwd: "/tmp/wt/a", agent: nil, explicitTitle: nil)]),
        WorkspaceState(
          name: "dormant", rootPath: "/tmp", activeTab: 0,
          tabs: [
            TabState(
              cwd: "/tmp/wt/c", agent: AgentSession(command: "claude", sessionId: "s-1"),
              explicitTitle: nil)
          ]),
      ])
    try JSONEncoder().encode(file).write(to: workspacesFile())
    return WindowController()
  }

  /// 前面タブは報告済み cwd と agent 状態を、休眠 workspace のタブは復元 cwd（agent 状態なし）を載せる。
  func testWorktreePaletteReceivesOccupancyOfEveryTabIncludingDormantWorkspaces() throws {
    let wc = try restore()
    let viewed = try XCTUnwrap(wc.current.tabs.first)
    viewed.surface!.currentPwd = "/tmp/wt/a/reported"
    setReportedState(viewed, "working")
    XCTAssertFalse(try XCTUnwrap(wc.regularWorkspaces.last).activated, "前提: 背景 workspace は休眠")

    wc.showWorktreePalette()
    defer { wc.dismissPalette() }

    let occupancies = try XCTUnwrap(wc.model.worktreePaletteProvider?.tabOccupancies)
    XCTAssertEqual(
      occupancies,
      [
        TabOccupancy(cwd: "/tmp/wt/a/reported", agentState: "working"),
        TabOccupancy(cwd: "/tmp/wt/c", agentState: nil),
      ], "全 workspace の全タブを実効 cwd と agent 状態で載せる（休眠 workspace も落とさない）")
    XCTAssertEqual(
      wc.model.worktreePaletteProvider?.tabs.map(\.isActive), [true, false],
      "アクティブなのは前面 workspace で選ばれているタブだけ")
  }

  /// 休眠ハーネスタブはエントリ復号・起床を伴わずに会話 DB の正本 cwd を占有判定へ載せ、
  /// DB 未存在時はキャッシュ cwd へフォールバックする。
  @MainActor
  func testDormantHarnessOccupancyUsesCanonicalDbCwdWithoutWakingAndFallsBackWhenMissing() throws {
    let brokenEntryConvId = UUID()
    let missingConvId = UUID()
    try seedBrokenEntryConversation(id: brokenEntryConvId, cwd: "/tmp/wt/canonical-harness")

    let file = WorkspacesFile(
      version: WorkspacePersistence.version, activeWorkspace: 0,
      workspaces: [
        WorkspaceState(
          name: "main", rootPath: "/tmp", activeTab: 0,
          tabs: [
            .terminal(cwd: "/tmp/wt/active"),
            .harness(cwd: "/tmp/wt/stale-cache", conversationId: brokenEntryConvId),
            .harness(cwd: "/tmp/wt/missing-in-db", conversationId: missingConvId),
          ])
      ])
    try JSONEncoder().encode(file).write(to: workspacesFile())

    let wc = WindowController(window: OrbeWindowFake())
    defer { wc.finalizeHarnessForTermination() }

    let dormantCanonical = wc.current.tabs[1]
    let dormantMissing = wc.current.tabs[2]
    XCTAssertFalse(dormantCanonical.activated)
    XCTAssertFalse(dormantMissing.activated)

    wc.showWorktreePalette()
    let occupancies = try XCTUnwrap(wc.model.worktreePaletteProvider?.tabOccupancies)
    XCTAssertEqual(
      occupancies.map(\.cwd),
      ["/tmp/wt/active", "/tmp/wt/canonical-harness", "/tmp/wt/missing-in-db"])
    XCTAssertFalse(dormantCanonical.activated, "占有判定で休眠ハーネスタブを起こさない")
    XCTAssertFalse(dormantMissing.activated, "フォールバック時も休眠ハーネスタブを起こさない")
    XCTAssertTrue(wc.harnessConversationStore.isAvailable)
    wc.dismissPalette()

    // 会話 DB が利用不可のときはキャッシュ cwd へフォールバックし、休眠ハーネスタブも起こさない。
    wc.harnessConversationStore.close()
    XCTAssertFalse(wc.harnessConversationStore.isAvailable)
    wc.showWorktreePalette()
    defer { wc.dismissPalette() }
    let fallbackOccupancies = try XCTUnwrap(wc.model.worktreePaletteProvider?.tabOccupancies)
    XCTAssertEqual(
      fallbackOccupancies.map(\.cwd),
      ["/tmp/wt/active", "/tmp/wt/stale-cache", "/tmp/wt/missing-in-db"],
      "DB 利用不可時は休眠ハーネスタブのキャッシュ cwd へフォールバックする")
    XCTAssertFalse(dormantCanonical.activated)
    XCTAssertFalse(dormantMissing.activated)
  }

  @MainActor
  private func seedBrokenEntryConversation(id: UUID, cwd: String) throws {
    guard case .opened(let opened) = HarnessConversationPersistence.open() else {
      return XCTFail("初期オープンに失敗した")
    }
    let store = HarnessConversationStore(opening: .opened(opened))
    defer { store.close() }
    let now = Date(timeIntervalSince1970: 1_760_000_000)
    XCTAssertTrue(
      store.syncConversation(
        .init(
          conversationId: id.uuidString, cwd: cwd, workspaceId: UUID(), workspaceRootPath: cwd,
          title: "正本会話", createdAt: now, updatedAt: now, clearClosure: false,
          sessions: [
            .init(
              id: "s1", seq: 1, kind: .claude, parentId: nil, role: nil, roleSource: nil,
              model: nil, agentSessionId: "agent-s1", startSeq: 0,
              newEntries: [.message(text: "hello")])
          ])))
    // エントリ JSON が壊れていてもヘッダ照会（SELECT cwd）は復号しないため正本 cwd を取得できる。
    try opened.database.db.run(
      "UPDATE entries SET payload_json = '{broken' WHERE conversation_id = ?",
      [.text(id.uuidString)])
  }

  /// 軽量ヘッダ照会は DB エラー時にも `faultIfBroken` / `onFault` を発火せず `nil` を返す。
  @MainActor
  func testReadOnlyCanonicalCwdReturnsNilWithoutFaultingStoreOnDbError() throws {
    guard case .opened(let opened) = HarnessConversationPersistence.open() else {
      return XCTFail("初期オープンに失敗した")
    }
    var faults: [String] = []
    let store = HarnessConversationStore(opening: .opened(opened), onFault: { faults.append($0) })
    defer { store.close() }

    try opened.database.db.run("PRAGMA foreign_keys = OFF", [])
    try opened.database.db.run("DROP TABLE conversations", [])

    XCTAssertNil(store.readOnlyCanonicalCwd(for: UUID().uuidString))
    XCTAssertTrue(store.isAvailable, "読み取り専用照会の失敗で DB 接続を遮断しない")
    XCTAssertEqual(faults, [], "読み取り専用照会の失敗で onFault を発火しない")
  }
}
