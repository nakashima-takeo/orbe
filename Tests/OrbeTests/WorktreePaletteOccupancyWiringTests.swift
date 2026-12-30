import AppKit
import Foundation
import OrbeEditorCore
import OrbeTerminalCore
import OrbeTerminalWire
import OrbeTestSupport
import XCTest

@testable import Orbe

final class WorktreePaletteOccupancyWiringTests: OrbeTestCase {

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
    return WindowController(terminals: TabTerminalsFake())
  }

  @MainActor
  func testWorktreePaletteReceivesOccupancyOfEveryTabIncludingDormantWorkspaces() throws {
    let wc = try restore()
    let viewed = try XCTUnwrap(wc.current.tabs.first)
    viewed.report(.pwd("/tmp/wt/a/reported"))
    setReportedState(viewed, "working")
    XCTAssertFalse(try XCTUnwrap(wc.regularWorkspaces.last).activated, "前提: 背景 workspace は休眠")
    let edited = try openDocument("edited.txt", in: viewed, of: wc)
    let saved = try openDocument("saved.txt", in: viewed, of: wc)
    edit(edited)
    wc.session.foldersUsedByJobs = { ["/tmp/wt/d"] }

    wc.showWorktreePalette()
    defer { wc.dismissPalette() }

    let provider = try XCTUnwrap(wc.model.worktreePaletteProvider)
    XCTAssertEqual(
      provider.usage.occupancies,
      [
        .tab(cwd: "/tmp/wt/a/reported", agentState: "working"),
        .tab(cwd: "/tmp/wt/c", agentState: nil),
        .tab(cwd: HomeFolder.url.path, agentState: nil),
        .unsavedDocument(path: edited.url.path), .job(path: "/tmp/wt/d"),
      ],
      "全 workspace の全タブを実効 cwd と agent 状態で載せ（休眠 workspace も Home の固定のタブも落とさない）、保存済みの文書は載せない")
    XCTAssertEqual(
      provider.usage.tabs.map(\.isActive), [true, false, false],
      "アクティブなのは前面 workspace で選ばれているタブだけ")

    edit(saved)
    XCTAssertEqual(
      Set(provider.currentUsage().unsavedDocuments), [edited.url.path, saved.url.path])
  }

  private struct Listing {
    let wc: WindowController
    let terminals: TabTerminalsFake
    let worktree: String

    func finish() throws {
      terminals.finishListing([
        RunningTerminal(
          id: TerminalID(1), title: nil, workingDirectory: worktree,
          kept: try KeptTab(tabId: 1).encoded())
      ])
    }
  }

  /// 動いているシェルが、保存した作業フォルダーから、別の作業場へ移っている。
  private func awaitListing(in repo: TempGitRepo) throws -> Listing {
    let worktree = repo.root + "-wt"
    XCTAssertTrue(repo.git(["worktree", "add", "-q", worktree, "-b", "feat/x"]).isSuccess)
    let file = WorkspacesFile(
      version: WorkspacePersistence.version, activeWorkspace: 0,
      workspaces: [
        WorkspaceState(
          name: "main", rootPath: repo.root, activeTab: 0,
          tabs: [.terminal(cwd: repo.root, id: 1)])
      ])
    try JSONEncoder().encode(file).write(to: workspacesFile())
    let terminals = TabTerminalsFake()
    terminals.isListing = true
    return Listing(
      wc: WindowController(window: OrbeWindowFake(), terminals: terminals), terminals: terminals,
      worktree: worktree)
  }

  @MainActor
  func testCleaningIsNotOfferedUntilTheRunningTerminalsAreListed() throws {
    let repo = try TempGitRepo()
    let listing = try awaitListing(in: repo)
    let wc = listing.wc
    wc.showWorktreePalette()
    defer { wc.dismissPalette() }
    let palette = try XCTUnwrap(wc.model.worktreePalette)
    let provider = try XCTUnwrap(wc.model.worktreePaletteProvider)
    pumpMain(until: { provider.facts.remoteFetchLanded }, timeout: 30, "前提: git の情報が揃う")
    XCTAssertTrue(provider.probingPaths.isEmpty, "動いているシェルの場所が分からないうちに、分類のための調べを始める")
    XCTAssertNil(palette.classification, "動いているシェルの場所が分からないうちに分類する")
    XCTAssertTrue(palette.classificationPending)

    try listing.finish()

    XCTAssertFalse(provider.probingPaths.isEmpty, "対の確認: 一覧が届くと、同じ処理の中で調べを始める")
    pumpMain(until: { palette.classification != nil }, timeout: 30, "一覧が届いても分類しない")
    XCTAssertEqual(
      palette.classification?.first { $0.branch == "feat/x" }?.group, .inUse,
      "動いているシェルの作業場を消せる")
  }

  @MainActor
  func testOnlyThePaletteReopenedBeforeTheListArrivesIsClassified() throws {
    let repo = try TempGitRepo()
    let listing = try awaitListing(in: repo)
    let wc = listing.wc
    wc.showWorktreePalette()
    let closed = try XCTUnwrap(wc.model.worktreePalette)
    weak let provider = wc.model.worktreePaletteProvider
    pumpMain(
      until: { provider?.facts.remoteFetchLanded == true }, timeout: 30, "前提: git の情報が揃う")
    wc.dismissPalette()
    pumpMain(until: { provider == nil }, timeout: 30, "閉じたパレットが一覧を待ち続ける")
    wc.showWorktreePalette()
    defer { wc.dismissPalette() }
    let reopened = try XCTUnwrap(wc.model.worktreePalette)

    try listing.finish()

    pumpMain(until: { reopened.classification != nil }, timeout: 30, "開き直したパレットを分類しない")
    XCTAssertEqual(
      reopened.classification?.first { $0.branch == "feat/x" }?.group, .inUse,
      "動いているシェルの作業場を消せる")
    XCTAssertNil(closed.classification, "閉じたパレットに分類が届く")
  }

  @MainActor
  private func openDocument(
    _ name: String, in tab: WorkspaceTab, of wc: WindowController
  ) throws -> EditorDocument {
    let url = TestScratch.caseDir.appendingPathComponent(name)
    try "one\n".write(to: url, atomically: true, encoding: .utf8)
    return try wc.faces(of: tab.group).editor.open(url, as: .pinned)
  }

  @MainActor
  private func edit(_ document: EditorDocument) {
    document.surface.placeView.perform(Selector(("insertText:")), with: "x")
  }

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

    let wc = WindowController(window: OrbeWindowFake(), terminals: TabTerminalsFake())
    defer { wc.session.finalizeHarnessForTermination() }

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
              id: "s1", seq: 1, kind: .claude, parentId: nil, agent: nil, agentSource: nil,
              model: nil, agentSessionId: "agent-s1", startSeq: 0,
              newEntries: [.message(text: "hello")])
          ])))
    try opened.database.db.run(
      "UPDATE entries SET payload_json = '{broken' WHERE conversation_id = ?",
      [.text(id.uuidString)])
  }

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
              id: "s1", seq: 1, kind: .claude, parentId: nil, agent: nil, agentSource: nil,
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

    XCTAssertThrowsError(try store.listConversations())
    XCTAssertFalse(store.isAvailable)
    XCTAssertEqual(faults.count, 1)
  }
}
