import AppKit
import Foundation
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe

/// worktree パレットに渡す占有（`WorktreeOccupancy`）が、全 workspace × 全タブ（休眠 workspace と Home の固定のタブも含む）と
/// エディターの未保存の文書から組まれることを固定する。占有は「使用中の worktree は消せない」の判定材料で、
/// 前面 workspace だけを見ると背景で開いたままの worktree を掃除でき、未保存の文書を占有から落とすと編集を保存先ごと失う。
/// どのタブがアクティブかは Branches の一覧の「現在」の材料で、取り違えると別の worktree に「現在」が付く。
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

  /// 前面タブは報告済み cwd と agent 状態を、休眠 workspace のタブは復元 cwd（agent 状態なし）を載せる。文書は未保存のものだけを、
  /// タブの cwd の外にあるものも含めて載せる。削除の直前に読む値には、パレットを開いた後にできた未保存の文書も入る。
  @MainActor
  func testWorktreePaletteReceivesOccupancyOfEveryTabIncludingDormantWorkspaces() throws {
    let wc = try restore()
    let viewed = try XCTUnwrap(wc.current.tabs.first)
    viewed.surface!.currentPwd = "/tmp/wt/a/reported"
    setReportedState(viewed, "working")
    XCTAssertFalse(try XCTUnwrap(wc.regularWorkspaces.last).activated, "前提: 背景 workspace は休眠")
    let edited = try openDocument("edited.txt", in: viewed)
    let saved = try openDocument("saved.txt", in: viewed)
    edit(edited)

    wc.showWorktreePalette()
    defer { wc.dismissPalette() }

    let provider = try XCTUnwrap(wc.model.worktreePaletteProvider)
    XCTAssertEqual(
      provider.usage.occupancies,
      [
        .tab(cwd: "/tmp/wt/a/reported", agentState: "working"),
        .tab(cwd: "/tmp/wt/c", agentState: nil),
        .tab(cwd: HomeFolder.url.path, agentState: nil),
        .unsavedDocument(path: edited.url.path),
      ],
      "全 workspace の全タブを実効 cwd と agent 状態で載せ（休眠 workspace も Home の固定のタブも落とさない）、保存済みの文書は載せない")
    XCTAssertEqual(
      provider.usage.tabs.map(\.isActive), [true, false, false],
      "アクティブなのは前面 workspace で選ばれているタブだけ")

    edit(saved)
    XCTAssertEqual(
      Set(provider.currentUsage().unsavedDocuments), [edited.url.path, saved.url.path])
  }

  /// どのタブの cwd とも別のフォルダのファイルを、タブのエディターで開く。
  @MainActor
  private func openDocument(_ name: String, in tab: WorkspaceTab) throws -> EditorDocument {
    let url = TestScratch.caseDir.appendingPathComponent(name)
    try "one\n".write(to: url, atomically: true, encoding: .utf8)
    return try tab.group.editor.open(url, as: .pinned)
  }

  @MainActor
  private func edit(_ document: EditorDocument) {
    document.surface.placeView.perform(Selector(("insertText:")), with: "x")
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
    let occupancies = try XCTUnwrap(wc.model.worktreePaletteProvider?.usage.occupancies)
    XCTAssertEqual(
      occupancies.map(\.path),
      [
        "/tmp/wt/active", "/tmp/wt/canonical-harness", "/tmp/wt/missing-in-db", HomeFolder.url.path,
      ])
    XCTAssertFalse(dormantCanonical.activated, "占有判定で休眠ハーネスタブを起こさない")
    XCTAssertFalse(dormantMissing.activated, "フォールバック時も休眠ハーネスタブを起こさない")
    XCTAssertTrue(wc.harnessConversationStore.isAvailable)
    wc.dismissPalette()

    // 会話 DB が利用不可のときはキャッシュ cwd へフォールバックし、休眠ハーネスタブも起こさない。
    wc.harnessConversationStore.close()
    XCTAssertFalse(wc.harnessConversationStore.isAvailable)
    wc.showWorktreePalette()
    defer { wc.dismissPalette() }
    let fallbackOccupancies = try XCTUnwrap(wc.model.worktreePaletteProvider?.usage.occupancies)
    XCTAssertEqual(
      fallbackOccupancies.map(\.path),
      ["/tmp/wt/active", "/tmp/wt/stale-cache", "/tmp/wt/missing-in-db", HomeFolder.url.path],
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

  /// 軽量ヘッダ照会は実 `SQLITE_NOTADB` 発生時にも `faultIfBroken` / `onFault` を発火せず `nil` を返す。
  @MainActor
  func testReadOnlyCanonicalCwdReturnsNilWithoutFaultingStoreOnDbError() throws {
    let folder = TestScratch.caseDir.appendingPathComponent(
      "corrupt/conversations", isDirectory: true)
    let convId = UUID()
    let expectedCwd = "/tmp/wt/corrupt-read-only"
    let seed = HarnessConversationStore.open(folder: folder, pruneOnOpen: false)
    let now = Date(timeIntervalSince1970: 1_760_000_000)
    XCTAssertTrue(
      seed.syncConversation(
        .init(
          conversationId: convId.uuidString, cwd: expectedCwd, workspaceId: UUID(),
          workspaceRootPath: expectedCwd, title: "破損耐性", createdAt: now, updatedAt: now,
          clearClosure: false,
          sessions: [
            .init(
              id: "s1", seq: 1, kind: .claude, parentId: nil, role: nil, roleSource: nil,
              model: nil, agentSessionId: "agent-s1", startSeq: 0, newEntries: [])
          ])))
    seed.close()

    let dbFile = folder.appendingPathComponent("db.sqlite")
    let raw = try SQLiteDatabase(url: dbFile)
    try raw.exec("PRAGMA journal_mode = DELETE; PRAGMA cache_size = 0;")
    let caches = try HarnessConversationDatabase.verifyAndLoadInitial(raw)
    var faults: [String] = []
    let store = HarnessConversationStore(
      opening: .opened(.init(database: HarnessConversationDatabase(raw), modelCaches: caches)),
      onFault: { faults.append($0) })
    defer { store.close() }
    XCTAssertEqual(store.readOnlyCanonicalCwd(for: convId.uuidString), expectedCwd)

    let size =
      (try FileManager.default.attributesOfItem(atPath: dbFile.path)[.size] as? Int) ?? 4096
    let handle = try FileHandle(forUpdating: dbFile)
    try handle.seek(toOffset: 0)
    try handle.write(contentsOf: Data(repeating: 0xFF, count: size))
    try handle.close()
    try raw.exec("PRAGMA shrink_memory;")

    XCTAssertNil(store.readOnlyCanonicalCwd(for: convId.uuidString))
    XCTAssertTrue(store.isAvailable, "SQLITE_NOTADB でも読み取り専用照会は DB 接続を遮断しない")
    XCTAssertEqual(faults, [], "SQLITE_NOTADB でも読み取り専用照会は onFault を発火しない")

    // 対の検証: 同じ破損 DB へ通常照会を行うと SQLITE_NOTADB で isAvailable == false・onFault 1 回。
    XCTAssertThrowsError(try store.listConversations())
    XCTAssertFalse(store.isAvailable)
    XCTAssertEqual(faults.count, 1)
  }
}
