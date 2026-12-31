import Foundation
import OrbePaths
import OrbeTerminalCore
import OrbeTerminalWire
import OrbeTestSupport
import XCTest

@testable import Orbe

final class SessionControllerSessionTitleTests: OrbeTestCase {
  private let (front, back) = (UUID(), UUID())
  private var tabTerminals = TabTerminalsFake()

  override func setUp() {
    super.setUp()
    AppStatePersistence.save(
      AppStateFile(cachedShellPath: "/usr/bin:/bin", preferredLanguage: "ja"))
    tabTerminals = TabTerminalsFake()
    tabTerminals.isListing = true
  }

  func testAConversationIsFollowedFromStartToEndWithoutAWindow() throws {
    let session = try start([.terminal(cwd: "/tmp", id: 1)])
    let recorder = TabEventRecorder(session)
    defer { recorder.teardown() }

    try assertFollowsAConversation(session, recorder)
  }

  func testAConversationIsFollowedFromStartToEndWhileTheScreenIsClosed() throws {
    for wasOpened in [false, true] {
      try save([.terminal(cwd: "/tmp", id: 1)])
      tabTerminals = TabTerminalsFake()
      tabTerminals.isListing = true
      let window = OrbeWindowFake()
      let wc = WindowController(window: window, terminals: tabTerminals)
      if wasOpened {
        window.bringToFront()
        window.isKey = true
        window.isKey = false
        window.isScreenOpen = false
      } else {
        window.startUnopened()
      }
      let recorder = TabEventRecorder(wc)
      defer { recorder.teardown() }

      try assertFollowsAConversation(
        wc.session, recorder, wasOpened ? "画面を閉じた後" : "画面を一度も開いていない")

      XCTAssertFalse(window.isOpen)
    }
  }

  func testReconnectedTabsShowTheirConversationNamesAndFollowLaterChanges() throws {
    let conversations = (1...2).map { AgentSession(command: "agy", sessionId: "ag-\($0)") }
    for conversation in conversations { try write("最初の会話名", as: conversation) }
    let session = try start([.terminal(cwd: "/tmp", agent: conversations[0], id: 1)])

    tabTerminals.finishListing(
      try [1, 2].map { try running($0, title: "raw", agent: conversations[$0 - 1]) })

    let tabs = try [1, 2].map { try XCTUnwrap(session.controlResolveTab($0)) }
    pumpMain(until: { titles(of: tabs) == ["最初の会話名", "最初の会話名"] }, "\(titles(of: tabs))")
    for conversation in conversations { try write("次の会話名", as: conversation) }
    pumpMain(until: { titles(of: tabs) == ["次の会話名", "次の会話名"] }, "\(titles(of: tabs))")
  }

  func testAReconnectedTabDropsTheNameOfAConversationThatIsNoLongerItsOwn() throws {
    let previous = AgentSession(command: "agy", sessionId: "ag-1")
    try write("前の会話名", as: previous)
    for agent in [nil, AgentSession(command: "agy", sessionId: "ag-2")] {
      tabTerminals.isListing = true
      let session = try start([.terminal(cwd: "/tmp", agent: previous, id: 1)])
      let tab = try XCTUnwrap(session.controlResolveTab(1))
      pumpMain(until: { titles(of: [tab]) == ["前の会話名"] }, "前提: 起動前のタブに会話名が出る")

      tabTerminals.finishListing([try running(1, title: "raw", agent: agent)])

      XCTAssertEqual(titles(of: [tab]), ["raw"], "\(String(describing: agent))")
    }
  }

  func testATitleGivenAfterAConversationEndedWhileOrbeWasClosedStays() throws {
    let ended = AgentSession(command: "claude", sessionId: "s-1")
    let session = try start([.terminal(cwd: "/tmp", agent: ended, id: 1)])
    tabTerminals.finishListing([try running(1, title: "next", agent: ended)])
    let tab = try XCTUnwrap(session.controlResolveTab(1))

    clearAgentState(tab)

    XCTAssertEqual(titles(of: [tab]), ["next"])
  }

  func testATabNotYetStartedGetsItsConversationNameUnderItsNewNumber() throws {
    let late = AgentSession(command: "agy", sessionId: "ag-1")
    let early = AgentSession(command: "agy", sessionId: "ag-2")
    try write("先に読める会話名", as: early)
    let session = try start(
      [.terminal(cwd: "/tmp", id: 5)],
      back: [
        .terminal(cwd: "/tmp", agent: late, id: 6), .terminal(cwd: "/tmp", agent: early, id: 7),
      ])
    let tabs = session.workspaces[1].tabs
    pumpMain(until: { titles(of: tabs) == ["tmp", "先に読める会話名"] }, "前提: 前の番号での解決が終わる")
    try write("後から読める会話名", as: late)

    tabTerminals.finishListing([try running(6, kept: KeptTab(tabId: 5, workspaceId: front))])

    XCTAssertNotEqual(tabs[0].id, 6, "前提: 番号が変わる")
    pumpMain(until: { titles(of: tabs).first == "後から読める会話名" }, "\(titles(of: tabs))")
    XCTAssertFalse(tabs[0].activated)
  }

  func testTitleEventsContinueUnderTheNewNumberOfATab() throws {
    let session = try start([.terminal(cwd: "/tmp", id: 5), .terminal(cwd: "/tmp", id: 6)])
    let renumbered = session.current.tabs[1]
    tabTerminals.finishListing([
      try running(5), try running(6, kept: KeptTab(tabId: 5, workspaceId: front)),
    ])
    XCTAssertNotEqual(renumbered.id, 6, "前提: 番号が変わる")
    let recorder = TabEventRecorder(session)
    defer { recorder.teardown() }

    renumbered.report(.title("tmp"))
    renumbered.report(.title("vim"))

    XCTAssertEqual(recorder.take(), [.title("vim", renumbered.id)])
  }

  func testClosingATabStopsWatchingTheRecordOfItsConversation() throws {
    let (session, record) = try startWatchingARecord()

    session.closeTab(try XCTUnwrap(session.controlResolveTab(1)), origin: .controlAPI)

    pumpMain(until: { openDescriptors(of: record).isEmpty }, "閉じたタブの会話の記録を監視し続けている")
  }

  func testReleasingTheSessionStopsWatchingTheRecords() throws {
    weak var released: SessionController?
    let record = try autoreleasepool {
      let (session, record) = try startWatchingARecord()
      released = session
      return record
    }

    pumpMain(until: { released == nil }, "前提: 状態の持ち主が解放される")
    pumpMain(until: { openDescriptors(of: record).isEmpty }, "会話の記録を監視し続けている")
  }

  func testATabNeverShownIsClosedUnderItsConversationNameAndThenShowsItsFolder() throws {
    let paths = TerminalHostPaths(stateDirectory: TestScratch.caseDir)
    let listener = try UnixSocket.listen(at: paths.socket)
    defer { close(listener) }
    let link = MainActor.assumeIsolated {
      TerminalHostLink(paths) { _ throws(TerminalHostLink.ConnectFailure) in throw .notBundled }
    }
    let terminals = HostTerminals(paths, link: link, hostState: .connected)
    leaveAtTeardown(terminals)
    let conversation = AgentSession(command: "agy", sessionId: "ag-1")
    try write("会話名", as: conversation)
    let session = try start([], terminals: terminals)
    let kept = KeptTab(tabId: 7, workspaceId: back, agent: conversation)
    terminals.onListed?([try running(7, kept: kept)], false)
    nextTurn()
    let host = FramedConnection(
      descriptor: try UnixSocket.accept(from: listener), receiveQueue: .main, sendQueue: .main)
    defer { host.close() }
    host.begin(onFrame: { _ in }, onClose: {})
    let tab = try XCTUnwrap(session.controlResolveTab(7))

    let state = TerminalState(
      title: "/tmp/next", workingDirectory: "/tmp/next", isReadingPassword: false, isAtPrompt: false
    )
    host.send(HostMessage.attached.frames + HostMessage.state(state).frames)
    pumpMain(until: { tab.cwd == "/tmp/next" && titles(of: [tab]) == ["会話名"] }, "会話名が出る")
    host.send(HostMessage.exited(ShellExit(status: .code(0), runtime: .zero)).frames)
    pumpMain(until: { tab.terminalBody?.agentSlot == AgentSlot.none }, "シェルの終了が届く")

    XCTAssertEqual(session.sessionLog.lastEvent(sessionId: "ag-1")?.closeTitle, "会話名")
    XCTAssertEqual(titles(of: [tab]), ["t/next"])
  }

  private func save(_ frontTabs: [TabState], back backTabs: [TabState] = []) throws {
    XCTAssertTrue(
      WorkspacePersistence.save(
        WorkspacesFile(
          version: WorkspacePersistence.version, activeWorkspace: 0,
          workspaces: [
            WorkspaceState(
              name: "front", rootPath: "/tmp", activeTab: 0, tabs: frontTabs, id: front),
            WorkspaceState(name: "back", rootPath: "/tmp", activeTab: 0, tabs: backTabs, id: back),
          ])))
  }

  private func start(
    _ frontTabs: [TabState], back backTabs: [TabState] = [], terminals: HostTerminals? = nil
  ) throws -> SessionController {
    try save(frontTabs, back: backTabs)
    let session = SessionController(terminals: terminals ?? tabTerminals)
    session.start()
    return session
  }

  private func startWatchingARecord() throws -> (session: SessionController, record: URL) {
    let conversation = AgentSession(command: "agy", sessionId: "ag-1")
    let record = try write("会話名", as: conversation)
    let session = try start([
      .terminal(cwd: "/tmp", agent: conversation, id: 1), .terminal(cwd: "/tmp", id: 2),
    ])
    tabTerminals.finishListing([
      try running(1, title: "raw", agent: conversation), try running(2),
    ])
    let tab = try XCTUnwrap(session.controlResolveTab(1))
    pumpMain(until: { titles(of: [tab]) == ["会話名"] }, "前提: 会話名が出る")
    pumpMain(until: { !openDescriptors(of: record).isEmpty }, "前提: 会話の記録を監視している")
    return (session, record)
  }

  private func assertFollowsAConversation(
    _ session: SessionController, _ recorder: TabEventRecorder, _ screen: String = "画面が無い",
    line: UInt = #line
  ) throws {
    let first = AgentSession(command: "agy", sessionId: "ag-1")
    try write("最初の会話名", as: first)
    try write("次の会話名", as: AgentSession(command: "agy", sessionId: "ag-2"))
    tabTerminals.finishListing([try running(1)])
    let tab = try XCTUnwrap(session.controlResolveTab(1), line: line)
    _ = recorder.take()
    func waitForListedTitle(_ expected: String) {
      let listed = {
        try? session.controlListTabs(workspaceId: nil).get()
          .first { $0["tabId"] as? Int == tab.id }?["title"] as? String
      }
      pumpMain(until: { listed() == expected }, "\(screen): \(expected)", line: line)
    }

    setReportedState(tab, "waiting", command: "agy", sessionId: "ag-1")
    waitForListedTitle("最初の会話名")
    try write("途中で変えた会話名", as: first)
    waitForListedTitle("途中で変えた会話名")
    pumpMain(
      until: { session.attention.list.rows.map(\.tabTitle) == ["途中で変えた会話名"] },
      "\(screen): 未読の一覧に会話名が出ない", line: line)
    setReportedState(tab, "working", command: "agy", sessionId: "ag-2")
    waitForListedTitle("次の会話名")
    clearAgentState(tab)
    waitForListedTitle("tmp")

    XCTAssertEqual(
      recorder.take().filter { $0.kind == "title" },
      ["最初の会話名", "途中で変えた会話名", "tmp", "次の会話名", "tmp"].map { .title($0, tab.id) },
      screen, line: line)
  }

  private func titles(of tabs: [WorkspaceTab]) -> [String] {
    tabs.map { $0.displayTitle(workspaceRoot: "/tmp") }
  }

  private func running(_ id: Int, title: String? = nil, agent: AgentSession? = nil) throws
    -> RunningTerminal
  {
    try running(id, title: title, kept: KeptTab(tabId: id, workspaceId: front, agent: agent))
  }

  private func running(_ id: Int, title: String? = nil, kept: KeptTab) throws -> RunningTerminal {
    RunningTerminal(
      id: TerminalID(id), title: title, workingDirectory: "/tmp", kept: try kept.encoded())
  }

  @discardableResult
  private func write(_ title: String, as conversation: AgentSession) throws -> URL {
    let folder = try XCTUnwrap(AgentSessionTitleReader.rootsOverride).agyAnnotationsDir
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let record = folder.appendingPathComponent("\(try XCTUnwrap(conversation.sessionId)).pbtxt")
    try Data("title: \"\(title)\"\n".utf8).write(to: record, options: .atomic)
    return record
  }
}
