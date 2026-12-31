import Foundation
import OrbeTerminalCore
import OrbeTerminalWire
import OrbeTestSupport
import XCTest

@testable import Orbe

final class SessionControllerTests: OrbeTestCase {
  private var tabTerminals = TabTerminalsFake()

  override func setUp() {
    super.setUp()
    AppStatePersistence.save(
      AppStateFile(cachedShellPath: "/usr/bin:/bin", preferredLanguage: "ja"))
    tabTerminals = TabTerminalsFake()
  }

  private func start(_ workspaces: [WorkspaceState] = []) throws -> SessionController {
    if !workspaces.isEmpty {
      XCTAssertTrue(
        WorkspacePersistence.save(
          WorkspacesFile(
            version: WorkspacePersistence.version, activeWorkspace: 0, workspaces: workspaces)))
    }
    return start()
  }

  private func start() -> SessionController {
    let session = SessionController(terminals: tabTerminals)
    session.start()
    return session
  }

  private func workspace(_ name: String, _ tabs: [TabState], id: UUID = UUID()) -> WorkspaceState {
    WorkspaceState(name: name, rootPath: "/tmp", activeTab: 0, tabs: tabs, id: id)
  }

  private func terminal(_ tabId: Int) -> TabTerminalFake? {
    tabTerminals.made.last { $0.tabId == tabId }
  }

  private func savedFile() throws -> WorkspacesFile { try XCTUnwrap(WorkspacePersistence.load()) }

  @MainActor func testASavedFileIsRestoredAndSavedAgainUnchanged() throws {
    HomeFolder.urlOverride = URL(fileURLWithPath: "/work/home", isDirectory: true)
    let fixture = try SavedWorkspaces.fixture()
    try fixture.write(to: workspacesFile())

    let session = start()
    pumpMain(until: { terminal(31)?.launches.count == 1 }, "選んでいないタブが起動しない")

    XCTAssertEqual(session.activeTab?.id, 32)
    XCTAssertEqual(terminal(32)?.launches.map(\.cwd), ["/work/web/docs"])
    XCTAssertEqual(terminal(11)?.launches.count, 0, "背景の workspace は、選ぶまで起動しない")
    XCTAssertTrue(session.flushSave())
    XCTAssertEqual(
      try SavedWorkspaces.comparable(Data(contentsOf: workspacesFile())),
      try SavedWorkspaces.comparable(fixture))
  }

  @MainActor func testTheFirstLaunchOpensATerminalAndHome() throws {
    let session = start()

    XCTAssertEqual(session.current.name, "default")
    XCTAssertEqual(session.current.tabs.map(\.activated), [true])
    XCTAssertNotNil(session.store.home)
    XCTAssertTrue(session.flushSave())
    XCTAssertEqual(try savedFile().workspaces.map(\.tabs.count), [1, 0])
  }

  @MainActor func testTabsAreOpenedChosenAndClosed() throws {
    let session = try start([workspace("main", [.terminal(cwd: "/tmp", id: 1)])])

    let opened = try XCTUnwrap(session.openTab(workspaceIndex: 0, cwd: "/tmp", command: "make"))
    XCTAssertEqual(session.activeTab?.id, opened.tabId)
    XCTAssertEqual(terminal(opened.tabId)?.launches.map(\.command), ["make"])
    let hidden = try XCTUnwrap(
      session.openTab(workspaceIndex: 0, cwd: "/tmp", selection: .unselected))
    XCTAssertEqual(session.activeTab?.id, opened.tabId)
    XCTAssertEqual(terminal(hidden.tabId)?.launches.count, 1)
    session.select(0)
    XCTAssertEqual(session.activeTab?.id, 1)
    session.prevTab()
    XCTAssertEqual(session.activeTab?.id, hidden.tabId)

    session.closeTab(try XCTUnwrap(session.activeTab), origin: .controlAPI)
    XCTAssertEqual(session.current.tabs.map(\.id), [1, opened.tabId])
    XCTAssertEqual(session.activeTab?.id, opened.tabId)
    XCTAssertEqual(terminal(hidden.tabId)?.ending, .outOfWindow)
    terminal(opened.tabId)?.onEvent?(.closeRequested)
    XCTAssertEqual(session.current.tabs.map(\.id), [1])
    XCTAssertTrue(session.flushSave())
    XCTAssertEqual(try savedFile().workspaces[0].tabs.map(\.id), [1])
  }

  @MainActor func testWorkspacesAreCreatedChangedAndClosed() throws {
    let session = try start([workspace("main", [.terminal(cwd: "/tmp", id: 1)])])
    var removed: [UUID] = []
    session.onWorkspaceRemoved = { removed.append($0) }

    let created = try XCTUnwrap(session.createWorkspace(name: "web", rootPath: "/tmp"))
    XCTAssertEqual(session.current.id, created)
    XCTAssertEqual(session.current.tabs.map(\.activated), [true])
    session.renameWorkspace(session.activeWorkspace, to: "site")
    session.setWorkspaceDir(session.activeWorkspace, to: "/private/tmp")
    var layer = SettingsLayer()
    layer[SettingKeys.defaultAgent] = "codex"
    session.applySetting(SettingChange(SettingKeys.defaultAgent, "codex"), scope: .workspace)
    XCTAssertTrue(session.flushSave())
    let saved = try XCTUnwrap(savedFile().workspaces.first { $0.id == created })
    XCTAssertEqual(saved.name, "site")
    XCTAssertEqual(saved.rootPath, "/private/tmp")
    XCTAssertEqual(saved.settingsOverride, layer)

    session.switchWorkspace(to: 0)
    XCTAssertEqual(session.activeTab?.id, 1)
    session.closeWorkspace(
      try XCTUnwrap(session.workspaces.firstIndex { $0.id == created }), origin: .controlAPI)
    XCTAssertEqual(removed, [created])
    XCTAssertFalse(session.workspaces.contains { $0.id == created })
  }

  @MainActor func testMergingGroupsKeepsTheDocumentsOfTheGroupThatGoesAway() throws {
    let documents = { (paths: [String]) in
      EditorState.OpenDocuments(open: paths, active: paths[0])
    }
    let (a, b) = ("/work/one/a.txt", "/work/two/b.txt")
    let session = try start([
      WorkspaceState(
        name: "main", rootPath: "/tmp", activeTab: 0,
        tabs: [.terminal(cwd: "/work/one", id: 1), .terminal(cwd: "/work/two", id: 2)],
        groups: [
          GroupState(root: "/work/one", editor: EditorState(documents: documents([a]))),
          GroupState(root: "/work/two", editor: EditorState(documents: documents([b]))),
        ])
    ])
    var handedOver: EditorState.OpenDocuments?
    session.onChange = {
      if case .groupsMerging(_, let dest) = $0 { handedOver = dest.editorState.documents }
    }

    session.current.tabs[0].report(.pwd("/work/two"))

    XCTAssertEqual(handedOver, documents([b]), "知らせる時点では、残る側の一覧を変えない")
    XCTAssertTrue(session.flushSave())
    XCTAssertEqual(
      try savedFile().workspaces[0].groups,
      [GroupState(root: "/work/two", editor: EditorState(documents: documents([b, a])))])
  }

  @MainActor func testRunningTerminalsReturnToTheirTabsAndLostOnesAreReopened() throws {
    tabTerminals.isListing = true
    let id = UUID()
    let session = try start([
      workspace("main", [.terminal(cwd: "/tmp", id: 1), .terminal(cwd: "/tmp", id: 2)], id: id)
    ])
    var isListed = false
    session.whenListed { isListed = true }
    XCTAssertEqual(tabTerminals.made.map(\.launches.count), [0, 0])

    let report = AgentReport(state: "working", message: nil, stateChangedAt: Date())
    let kept = KeptTab(
      tabId: 1, workspaceId: id, agent: AgentSession(command: "claude", sessionId: "s-1"),
      report: report)
    tabTerminals.finishListing([
      RunningTerminal(
        id: TerminalID(1), title: nil, workingDirectory: "/tmp", kept: try kept.encoded())
    ])
    pumpMain(until: { terminal(2)?.launches.count == 1 }, "一覧に無いタブが起動しない")
    tabTerminals.finishCatchingUp()

    XCTAssertTrue(isListed)
    XCTAssertEqual(terminal(1)?.reconnections.map(\.id), [TerminalID(1)])
    XCTAssertEqual(session.current.tabs.map(\.agentState), ["working", nil])

    let lost = tabTerminals.made
    lost.forEach { $0.status = .lost }
    tabTerminals.onLost?(true)
    pumpMain(
      until: { [1, 2].allSatisfy { terminal($0)?.launches.count == 1 } }, "開き直した端末が起動しない")
    XCTAssertEqual(lost.map(\.ending), [.outOfWindow, .outOfWindow])
    XCTAssertEqual(session.current.tabs.map(\.id), [1, 2])
  }

  @MainActor func testChoosingAConversationOrHomeWakesIt() throws {
    let conversation = UUID()
    let session = try start([
      workspace(
        "main",
        [.terminal(cwd: "/tmp", id: 1), .harness(cwd: "/tmp", conversationId: conversation)]
      )
    ])
    let harness = session.current.tabs[1]
    let home = try XCTUnwrap(session.store.home).tab
    XCTAssertEqual([harness, home].map(\.activated), [false, false])

    session.select(1)
    XCTAssertTrue(session.activeTab === harness)
    session.select(.tab(home), inWorkspaceAt: try XCTUnwrap(session.store.workspaceIndex(of: home)))
    XCTAssertTrue(session.activeTab === home)

    for tab in [harness, home] {
      XCTAssertTrue(tab.activated)
      guard case .fresh = try XCTUnwrap(tab.harnessBody).binding else {
        return XCTFail("会話を始められる状態になっていない")
      }
    }
    XCTAssertTrue(session.flushSave())
    let saved = try savedFile()
    XCTAssertEqual(saved.homeSelected, true)
    XCTAssertEqual(
      saved.workspaces[0].tabs[1].payload, .harness(conversationId: conversation))
  }
}
