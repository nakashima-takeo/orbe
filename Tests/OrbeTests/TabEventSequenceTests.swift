import Foundation
import OrbeTerminalCore
import OrbeTerminalWire
import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class TabEventSequenceTests: OrbeTestCase {
  typealias Support = HarnessEngineTestSupport

  private(set) var tabTerminals = TabTerminalsFake()

  override func setUpWithError() throws {
    try super.setUpWithError()
    AppStatePersistence.save(
      AppStateFile(cachedShellPath: "/usr/bin:/bin", preferredLanguage: "ja"))
    tabTerminals = TabTerminalsFake()
  }

  func open(_ workspaces: [WorkspaceState]) throws -> WindowController {
    let file = WorkspacesFile(
      version: WorkspacePersistence.version, activeWorkspace: 0, workspaces: workspaces)
    try JSONEncoder().encode(file).write(to: workspacesFile())
    let window = OrbeWindowFake()
    window.isKey = true
    return WindowController(window: window, terminals: tabTerminals)
  }

  private func workspace(_ name: String, tabs: Int, active: Int = 0) -> WorkspaceState {
    WorkspaceState(
      name: name, rootPath: "/tmp", activeTab: active,
      tabs: Array(repeating: .terminal(cwd: "/tmp"), count: tabs))
  }

  private func waitUntilActiveTabsStart(_ wc: WindowController) {
    pumpMain(until: { wc.current.tabs.allSatisfy(\.activated) }, "前提: 前面のタブが起動している")
  }

  private func report(
    _ state: String, on tabId: Int, of wc: WindowController, message: String? = nil,
    sessionId: String? = nil
  ) throws {
    setReportedState(
      try XCTUnwrap(wc.session.controlResolveTab(tabId)), state,
      message: message.map { AgentMessage(text: $0, source: "tool") }, sessionId: sessionId)
  }

  func testADoneVisibleTabTurnsIdleRightAfterDone() throws {
    let wc = try open([workspace("main", tabs: 2)])
    waitUntilActiveTabsStart(wc)
    let ids = wc.current.tabs.map(\.id)
    let recorder = TabEventRecorder(wc)
    defer { recorder.teardown() }

    try report("working", on: ids[0], of: wc, sessionId: "s-1")
    try report("working", on: ids[0], of: wc, message: "調査中", sessionId: "s-1")
    try report("done", on: ids[0], of: wc, message: "終わりました", sessionId: "s-1")
    try report("done", on: ids[1], of: wc, sessionId: "s-2")
    try report("clear", on: ids[1], of: wc)

    XCTAssertEqual(
      recorder.take(),
      [
        .state("working", ids[0], session: "s-1"),
        .state("done", ids[0], message: "終わりました", session: "s-1"),
        .state("idle", ids[0], message: "終わりました", session: "s-1"),
        .state("done", ids[1], session: "s-2"),
        .state("clear", ids[1]),
      ])
  }

  func testClosingTheSelectedTabShowsTheNextTabBeforeItIsReportedClosed() throws {
    let wc = try open([workspace("main", tabs: 2)])
    waitUntilActiveTabsStart(wc)
    let ids = wc.current.tabs.map(\.id)
    try report("done", on: ids[1], of: wc, sessionId: "s-2")
    let recorder = TabEventRecorder(wc)
    defer { recorder.teardown() }

    try autoreleasepool { _ = try wc.session.controlCloseTab(tabId: ids[0]).get() }
    nextTurn()

    XCTAssertEqual(
      recorder.take(), [.state("idle", ids[1], session: "s-2"), .closed(ids[0])])
  }

  func testClosingAWorkspaceReportsItsSelectedTabLast() throws {
    for isFront in [true, false] {
      tabTerminals = TabTerminalsFake()
      let closing = workspace("closing", tabs: 3, active: 1)
      let staying = workspace("staying", tabs: 1)
      let wc = try open(isFront ? [closing, staying] : [staying, closing])
      waitUntilActiveTabsStart(wc)
      let index = isFront ? 0 : 1
      let ids = wc.workspaces[index].tabs.map(\.id)
      let next = wc.workspaces[1 - index].tabs[0].id
      if isFront {
        autoreleasepool {
          wc.session.switchWorkspace(to: 1)
          wc.session.switchWorkspace(to: 0)
        }
        try report("done", on: next, of: wc, sessionId: "s-1")
      }
      let recorder = TabEventRecorder(wc)
      defer { recorder.teardown() }

      autoreleasepool { wc.session.closeWorkspace(index, origin: .controlAPI) }
      nextTurn()

      XCTAssertEqual(
        recorder.take(),
        (isFront ? [.state("idle", next, session: "s-1")] : [])
          + [.closed(ids[0]), .closed(ids[2]), .closed(ids[1])],
        isFront ? "前面" : "背面")
    }
  }

  func testAnEndedShellThatKeepsItsScreenReportsClearOnce() throws {
    let endings: [(name: String, end: (TabTerminalFake) -> Void)] = [
      ("画面を残す終了", { $0.onEvent?(.exitedStayingOpen) }),
      ("起動の失敗", { $0.status = .launchFailed(.unreadableInput) }),
    ]
    for (name, end) in endings {
      tabTerminals = TabTerminalsFake()
      let wc = try open([workspace("main", tabs: 2)])
      waitUntilActiveTabsStart(wc)
      let ids = wc.current.tabs.map(\.id)
      try report("working", on: ids[0], of: wc, sessionId: "s-1")
      let recorder = TabEventRecorder(wc)
      defer { recorder.teardown() }

      for id in ids { end(try XCTUnwrap(tabTerminals.made.last { $0.tabId == id })) }
      nextTurn()

      XCTAssertEqual(recorder.take(), [.state("clear", ids[0]), .state("clear", ids[1])], name)
    }
  }

  func testATerminalReportIsStillKeptOnceQuittingBegins() throws {
    let wc = try open([workspace("main", tabs: 1)])
    waitUntilActiveTabsStart(wc)
    let id = wc.current.tabs[0].id

    wc.session.beginTerminationGuard()
    try report("working", on: id, of: wc, sessionId: "s-1")

    let terminal = try XCTUnwrap(tabTerminals.made.last { $0.tabId == id })
    XCTAssertEqual(KeptTab(terminal.kept).report?.state, "working")
  }

  func testReopeningLostTerminalsReportsClearOnceForEveryTab() throws {
    let wc = try open([workspace("main", tabs: 2), workspace("back", tabs: 1)])
    waitUntilActiveTabsStart(wc)
    let ids = wc.current.tabs.map(\.id)
    try report("working", on: ids[0], of: wc, sessionId: "s-1")
    let recorder = TabEventRecorder(wc)
    defer { recorder.teardown() }

    tabTerminals.made.filter { ids.contains($0.tabId) }.forEach { $0.status = .lost }
    tabTerminals.onLost?(false)
    pumpMain(until: { wc.current.tabs.allSatisfy(\.activated) }, "開き直したタブが起動しない")
    nextTurn()

    XCTAssertEqual(
      recorder.take(), [.state("clear", ids[0], session: "s-1"), .state("clear", ids[1])])
  }

  func testReconnectingReportsStateThenFolderThenTitleForEachTab() throws {
    let workspaceId = UUID()
    tabTerminals.isListing = true
    let wc = try open([
      WorkspaceState(
        name: "main", rootPath: "/tmp", activeTab: 0,
        tabs: [1, 2, 3].map { .terminal(cwd: "/tmp", id: $0) }, id: workspaceId)
    ])
    let recorder = TabEventRecorder(wc)
    defer { recorder.teardown() }
    let question = AgentMessage(text: "続けますか", source: "tool")
    let since = Date(timeIntervalSince1970: 1)
    let reports = [
      1: AgentReport(state: "done", message: nil, stateChangedAt: since),
      2: AgentReport(state: "waiting", message: .text(question), stateChangedAt: since),
    ]
    let running = try reports.sorted { $0.key < $1.key }.map { id, report in
      RunningTerminal(
        id: TerminalID(id), title: "title \(id)", workingDirectory: "/private/tmp",
        kept: try KeptTab(
          tabId: id, workspaceId: workspaceId,
          agent: AgentSession(command: "claude", sessionId: "s-\(id)"), report: report
        ).encoded())
    }

    tabTerminals.finishListing(running)
    pumpMain(until: { wc.current.tabs.allSatisfy(\.activated) }, "一覧に無いタブが起動しない")
    nextTurn()

    XCTAssertEqual(
      recorder.take(),
      [
        .state("done", 1, session: "s-1"), .state("idle", 1, session: "s-1"),
        .pwd("/private/tmp", 1), .title("title 1", 1),
        .state("waiting", 2, message: "続けますか", session: "s-2"),
        .pwd("/private/tmp", 2), .title("title 2", 2),
      ])
  }
}
