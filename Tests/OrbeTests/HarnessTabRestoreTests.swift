import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class HarnessTabRestoreTests: OrbeTestCase {
  typealias Support = HarnessEngineTestSupport

  let baseTime = Date(timeIntervalSince1970: 1_760_000_000)
  var wire: ControlWire?

  override func setUpWithError() throws {
    try super.setUpWithError()
    AppStatePersistence.save(
      AppStateFile(cachedShellPath: "/usr/bin:/bin", preferredLanguage: "ja"))
  }

  override func tearDown() {
    wire?.teardown()
    wire = nil
    super.tearDown()
  }

  func seedConversation(
    in store: HarnessConversationStore,
    id: UUID,
    cwd: String,
    workspaceId: UUID = UUID(),
    workspaceRootPath: String? = nil,
    title: String = "会話タイトル",
    at time: Date? = nil,
    entries: [HarnessEntry] = [.message(text: "hello")],
    closedAt: Date? = nil,
    origin: HarnessConversationOrigin = .manual
  ) {
    let stamp = time ?? baseTime
    let ok = store.syncConversation(
      .init(
        conversationId: id.uuidString,
        cwd: cwd,
        workspaceId: workspaceId,
        workspaceRootPath: workspaceRootPath ?? cwd,
        title: title,
        createdAt: stamp,
        updatedAt: stamp,
        clearClosure: false,
        origin: origin,
        sessions: [
          .init(
            id: "s1", seq: 1, kind: .claude, parentId: nil, agent: nil, agentSource: nil,
            model: "fake-small", agentSessionId: "agent-s1", startSeq: 0, newEntries: entries)
        ]
      ))
    XCTAssertTrue(ok, "会話シードの保存に失敗した")
    if let closedAt {
      let marked = store.markClosed(
        id: id.uuidString,
        closure: HarnessConversationClosure(closedAt: closedAt, origin: .gesture, title: title),
        workspaceRootPath: workspaceRootPath ?? cwd
      )
      XCTAssertTrue(marked, "閉鎖マークの保存に失敗した")
    }
  }

  func writeWorkspaces(_ file: WorkspacesFile) throws {
    let data = try JSONEncoder().encode(file)
    try data.write(to: workspacesFile())
  }

  func makeDir(_ name: String) throws -> String {
    let url = TestScratch.caseDir.appendingPathComponent(name, isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url.path
  }

  func testLaunchHoldsPersistedHarnessConversationsAcrossPruneOnOpen() throws {
    let dir = try makeDir("hold")
    let heldId = UUID()
    let prunedId = UUID()
    do {
      let store = HarnessConversationStore.open(pruneOnOpen: false)
      defer { store.close() }
      seedConversation(in: store, id: heldId, cwd: dir, title: "保護", closedAt: baseTime)
      seedConversation(
        in: store, id: prunedId, cwd: dir, title: "回収対象",
        closedAt: baseTime.addingTimeInterval(1))
      for i in 0..<100 {
        seedConversation(
          in: store, id: UUID(), cwd: dir, title: "recent-\(i)",
          closedAt: baseTime.addingTimeInterval(TimeInterval(10 + i)))
      }
    }

    try writeWorkspaces(
      WorkspacesFile(
        version: WorkspacePersistence.version, activeWorkspace: 0,
        workspaces: [
          WorkspaceState(name: "front", rootPath: dir, activeTab: 0, tabs: []),
          WorkspaceState(
            name: "bg", rootPath: dir, activeTab: 0,
            tabs: [.harness(cwd: dir, conversationId: heldId)]),
        ]))

    let wc = WindowController(window: OrbeWindowFake())
    defer { wc.session.finalizeHarnessForTermination() }

    XCTAssertNoThrow(
      try wc.harnessConversationStore.loadConversation(id: heldId.uuidString),
      "workspaces.json が参照する 101 件目以降の閉鎖済み会話は回収されない")
    XCTAssertThrowsError(
      try wc.harnessConversationStore.loadConversation(id: prunedId.uuidString),
      "参照されていない古い閉鎖済み会話は回収される"
    ) { error in
      XCTAssertEqual(error as? HarnessStoreError, .conversationNotFound(prunedId.uuidString))
    }
  }

  func testRestoreDeduplicatesConversationIdsAcrossWorkspacesAndMapsActiveTab() throws {
    let dirA = try makeDir("dedup-a")
    let dirB = try makeDir("dedup-b")
    let dirDropped = try makeDir("dedup-dropped")
    let dup1 = UUID(uuidString: "AAAAAAAA-AAAA-4AAA-8AAA-AAAAAAAAAAAA")!
    let dup2 = UUID(uuidString: "BBBBBBBB-BBBB-4BBB-8BBB-BBBBBBBBBBBB")!
    let unique = UUID(uuidString: "CCCCCCCC-CCCC-4CCC-8CCC-CCCCCCCCCCCC")!

    let json = """
      {
        "version": \(WorkspacePersistence.version),
        "activeWorkspace": 0,
        "workspaces": [
          {"name": "emptyFront", "rootPath": "\(dirA)", "activeTab": 0, "tabs": []},
          {
            "name": "ws1",
            "rootPath": "\(dirA)",
            "activeTab": 2,
            "groups": [{"root": "\(dirDropped)", "editor": {"screen": "changes"}}],
            "tabs": [
              {"kind": "harness", "cwd": "\(dirA)", "conversationId": "\(dup1.uuidString)"},
              {"kind": "harness", "cwd": "\(dirDropped)", "conversationId": "\(dup1.uuidString.lowercased())"},
              {"kind": "harness", "cwd": "\(dirB)", "conversationId": "\(unique.uuidString)"}
            ]
          },
          {
            "name": "ws2",
            "rootPath": "\(dirA)",
            "activeTab": 1,
            "tabs": [
              {"kind": "harness", "cwd": "\(dirA)", "conversationId": "\(dup2.uuidString)"},
              {"kind": "harness", "cwd": "\(dirA)", "conversationId": "\(dup1.uuidString)"}
            ]
          },
          {
            "name": "ws3",
            "rootPath": "\(dirA)",
            "activeTab": 0,
            "tabs": [
              {"kind": "harness", "cwd": "\(dirA)", "conversationId": "\(dup2.uuidString)"}
            ]
          }
        ]
      }
      """
    try Data(json.utf8).write(to: workspacesFile())
    let wc = WindowController(window: OrbeWindowFake())
    defer { wc.session.finalizeHarnessForTermination() }

    let ws1 = try XCTUnwrap(wc.workspaces.first { $0.name == "ws1" })
    XCTAssertEqual(ws1.tabs.compactMap { $0.harnessBody?.conversationId }, [dup1, unique])
    XCTAssertEqual(
      wc.store.screen.selectedTab(in: ws1)?.harnessBody?.conversationId, unique, "前方が消えたぶん左詰めされる")
    XCTAssertFalse(
      wc.store.groups(in: ws1).contains { $0.key == dirDropped }, "除去タブ専用の group 状態は作らない")

    let ws2 = try XCTUnwrap(wc.workspaces.first { $0.name == "ws2" })
    XCTAssertEqual(ws2.tabs.compactMap { $0.harnessBody?.conversationId }, [dup2])
    XCTAssertEqual(
      wc.store.screen.selectedTab(in: ws2)?.harnessBody?.conversationId, dup2, "末尾の選択タブ除去は新末尾へクランプ")

    let ws3 = try XCTUnwrap(wc.workspaces.first { $0.name == "ws3" })
    XCTAssertTrue(ws3.tabs.isEmpty)
    XCTAssertEqual(wc.store.screen.selection(of: ws3), .empty, "全タブ除去で .empty になる")
  }

  func testJobTabsReturnToTheRightEndAtLaunch() throws {
    let (shared, other) = (try makeDir("shared"), try makeDir("other"))
    let (ofJob, ofUser) = (UUID(), UUID())
    do {
      let store = HarnessConversationStore.open(pruneOnOpen: false)
      defer { store.close() }
      seedConversation(in: store, id: ofJob, cwd: shared, origin: .job)
      seedConversation(in: store, id: ofUser, cwd: other)
    }
    let jobConversation = TabState.harness(
      cwd: shared, conversationId: ofJob, id: TestTabIds.next())
    let shell = TabState.terminal(cwd: shared, id: TestTabIds.next())
    let jobShell = TabState.terminal(cwd: shared, openedByJob: true, id: TestTabIds.next())
    let userConversation = TabState.harness(
      cwd: other, conversationId: ofUser, id: TestTabIds.next())
    try writeWorkspaces(
      WorkspacesFile(
        version: WorkspacePersistence.version, activeWorkspace: 0,
        workspaces: [
          WorkspaceState(
            name: "front", rootPath: shared, activeTab: 2,
            tabs: [jobConversation, shell, jobShell, userConversation])
        ]))

    let wc = WindowController(window: OrbeWindowFake())
    defer { wc.session.finalizeHarnessForTermination() }

    wc.flushChrome()
    XCTAssertEqual(wc.statusModel.strip.segments.map(\.isJob), [false, false, true])
    XCTAssertEqual(wc.statusModel.strip.ranges, [0..<1, 1..<2, 2..<4])
    XCTAssertEqual(wc.statusModel.selection, .tab(3), "選んでいたタブを選び続ける")
    let tabs = wc.current.tabs
    XCTAssertTrue(tabs[0].group === tabs[3].group, "左右に分かれても、エディターは 1 つ")

    wc.session.newTab()

    XCTAssertEqual(wc.store.screen.selectedTabIndex(in: wc.current), 1, "右端のタブから足しても、左に入る")
    wc.session.flushSave()
    XCTAssertEqual(
      try XCTUnwrap(WorkspacePersistence.load()).workspaces[0].tabs,
      [
        shell, .terminal(cwd: shared, id: wc.current.tabs[1].id), userConversation,
        jobConversation, jobShell,
      ])
  }

  func testHiddenAndBackgroundHarnessTabsStayDormantWhileHiddenTerminalsMount() throws {
    let dir = try makeDir("dormant")
    let hiddenHarnessState = TabState.harness(
      cwd: dir, conversationId: UUID(), explicitTitle: "hidden-h", id: TestTabIds.next())
    let bgHarnessState = TabState.harness(
      cwd: dir, conversationId: UUID(), explicitTitle: "bg-h", id: TestTabIds.next())
    try writeWorkspaces(
      WorkspacesFile(
        version: WorkspacePersistence.version, activeWorkspace: 0,
        workspaces: [
          WorkspaceState(
            name: "front", rootPath: dir, activeTab: 0,
            tabs: [
              .terminal(cwd: dir),
              hiddenHarnessState,
              .terminal(cwd: dir, agent: AgentSession(command: "claude", sessionId: "s-term")),
            ]),
          WorkspaceState(
            name: "bg", rootPath: dir, activeTab: 0,
            tabs: [bgHarnessState]),
        ]))

    let wc = WindowController(window: OrbeWindowFake())
    defer { wc.session.finalizeHarnessForTermination() }

    let front = try XCTUnwrap(wc.workspaces.first { $0.name == "front" })
    let hiddenHarness = front.tabs[1]
    let hiddenTerminal = front.tabs[2]
    let bg = try XCTUnwrap(wc.workspaces.first { $0.name == "bg" })
    let bgHarness = bg.tabs[0]

    XCTAssertEqual(front.dormantAgentCount(), 2, "dormantAgentCount は休眠端末と休眠ハーネスの双方を数える")
    pumpMain(until: { hiddenTerminal.activated }, "隠れ端末タブの自動起床")
    nextTurn()

    XCTAssertFalse(hiddenHarness.activated, "前面の隠れハーネスタブは自動起床しない")
    guard case .dormant = hiddenHarness.harnessBody?.binding else {
      return XCTFail("前面の隠れハーネスタブは .dormant のまま")
    }
    XCTAssertFalse(bgHarness.activated, "背景の選択中ハーネスタブも自動起床しない")
    guard case .dormant = bgHarness.harnessBody?.binding else {
      return XCTFail("背景のハーネスタブは .dormant のまま")
    }

    wc.session.flushSave()
    let reloaded = try XCTUnwrap(WorkspacePersistence.load())
    let savedFront = try XCTUnwrap(reloaded.workspaces.first { $0.name == "front" })
    XCTAssertEqual(savedFront.tabs[1], hiddenHarnessState)
    let savedBg = try XCTUnwrap(reloaded.workspaces.first { $0.name == "bg" })
    XCTAssertEqual(savedBg.tabs[0], bgHarnessState)
  }

  func testOpenAndRestoreHarnessTabEnforceUniquenessAndPlacementRules() throws {
    let dir = try makeDir("place")
    try writeWorkspaces(
      WorkspacesFile(
        version: WorkspacePersistence.version, activeWorkspace: 0,
        workspaces: [
          WorkspaceState(name: "front", rootPath: dir, activeTab: 0, tabs: []),
          WorkspaceState(name: "bg", rootPath: dir, activeTab: 0, tabs: []),
        ]))

    let wc = WindowController(window: OrbeWindowFake())
    defer { wc.session.finalizeHarnessForTermination() }

    let id1 = UUID()
    let id2 = UUID()
    let id3 = UUID()
    let bgOpened = try XCTUnwrap(
      wc.session.openHarnessTab(workspaceIndex: 1, cwd: dir, conversationId: id1, selects: true))
    let bgTab = try XCTUnwrap(wc.session.controlResolveTab(bgOpened.tabId))
    XCTAssertTrue(bgTab.activated, "新規ハーネスタブは背景 WS でも即座に activated になる")
    XCTAssertTrue(wc.store.containsHarnessConversation(id1))
    XCTAssertTrue(wc.store.presentSessionIds.isEmpty, "presentSessionIds にハーネスを含めない")

    XCTAssertNil(wc.session.openHarnessTab(workspaceIndex: 0, cwd: dir, conversationId: id1))
    XCTAssertNil(
      wc.session.restoreDormantHarnessTab(cwd: dir, conversationId: id1, intoWorkspaceAt: 0))
    XCTAssertNil(wc.session.openHarnessTab(workspaceIndex: 99, cwd: dir, conversationId: id2))

    let firstRef = try XCTUnwrap(
      wc.session.restoreDormantHarnessTab(cwd: dir, conversationId: id2, intoWorkspaceAt: 0))
    XCTAssertTrue(firstRef.tab.activated, "空の前面 WS の選択になったハーネスは即描画する")

    let secondRef = try XCTUnwrap(
      wc.session.restoreDormantHarnessTab(cwd: dir, conversationId: id3, intoWorkspaceAt: 0))
    XCTAssertFalse(secondRef.tab.activated, "非空の前面 WS の非選択ハーネスは休眠維持")

    wc.session.beginTerminationGuard()
    XCTAssertNil(wc.session.openHarnessTab(workspaceIndex: 0, cwd: dir, conversationId: UUID()))
    XCTAssertNil(
      wc.session.restoreDormantHarnessTab(cwd: dir, conversationId: UUID(), intoWorkspaceAt: 0))
  }
}
