import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

final class WindowControllerTerminalReplacementTests: OrbeTestCase {
  private(set) var tabTerminals = TabTerminalsFake()
  var terminals: [TabTerminalFake] { tabTerminals.made }

  override func setUp() {
    super.setUp()
    AppStatePersistence.save(AppStateFile(preferredLanguage: "ja"))
  }

  override func tearDown() {
    tabTerminals = TabTerminalsFake()
    super.tearDown()
  }

  func restore(
    tabCounts: [Int], window: OrbeWindow = OrbeWindow(), presentsUI: Bool = true
  ) throws -> WindowController {
    let file = WorkspacesFile(
      version: WorkspacePersistence.version, activeWorkspace: 0,
      workspaces: tabCounts.enumerated().map { index, count in
        WorkspaceState(
          name: "workspace \(index)", rootPath: "/tmp", activeTab: 0,
          tabs: Array(
            repeating: TabState(cwd: "/tmp", agent: nil, explicitTitle: nil), count: count))
      })
    try JSONEncoder().encode(file).write(to: workspacesFile())
    return WindowController(window: window, terminals: tabTerminals, presentsUI: presentsUI)
  }

  func waitUntilEveryTabStarts() {
    pumpMain(until: { terminals.allSatisfy { !$0.launches.isEmpty } }, "前提: どのタブも起動している")
  }

  func connect(to wc: WindowController) -> ControlWire {
    let wire = ControlWire(target: nil)
    ControlServer.shared.connect(wc)
    return wire
  }

  func testEachTerminalIsMadeForTheIdOfItsTab() throws {
    let wc = try restore(tabCounts: [2])
    _ = try wc.session.controlSpawn(workspaceId: nil, cwd: nil, command: nil, openedByJob: false)
      .get()

    let tabs = wc.current.tabs
    XCTAssertEqual(tabs.count, 3, "前提: 復元したタブが 2 枚と、新しく開いたタブが 1 枚ある")
    XCTAssertEqual(
      tabs.map { ($0.terminalBody?.terminal as? TabTerminalFake)?.tabId }, tabs.map(\.id))
  }

  func testControlInputReachesTheTabsTerminalInOrder() throws {
    let wc = try restore(tabCounts: [0])
    let tab = try wc.session.controlSpawn(
      workspaceId: nil, cwd: nil, command: nil, openedByJob: false
    )
    .get()
    let wire = connect(to: wc)
    defer { wire.teardown() }

    let responses = [
      wire.request(id: 1, method: "send_text", params: ["tabId": tab, "text": "ls"]),
      wire.request(id: 2, method: "send_key", params: ["tabId": tab, "key": "ctrl+c"]),
      wire.request(
        id: 3, method: "prompt_agent", params: ["tabId": tab, "text": "hello", "timeoutMs": 10]),
    ]

    for response in responses { XCTAssertNil(response?["error"]) }
    XCTAssertEqual(
      try XCTUnwrap(terminals.last).inputs,
      [
        .text("ls"), .key(try XCTUnwrap(ControlKey.parse("ctrl+c"))),
        .text("hello"), .key(try XCTUnwrap(ControlKey.parse("enter"))),
      ])
  }

  func testTabTextIsReturnedWhenTheTerminalAnswersLater() throws {
    let wc = try restore(tabCounts: [0])
    let tab = try wc.session.controlSpawn(
      workspaceId: nil, cwd: nil, command: nil, openedByJob: false
    )
    .get()
    let wire = connect(to: wc)
    defer { wire.teardown() }

    let visible = wire.request(id: 1, method: "get_tab_text", params: ["tabId": tab])
    let whole = wire.request(
      id: 2, method: "get_tab_text", params: ["tabId": tab, "scrollback": true])

    XCTAssertEqual(
      (visible?["result"] as? [String: Any])?["text"] as? String, TabTerminalFake.visibleText)
    XCTAssertEqual(
      (whole?["result"] as? [String: Any])?["text"] as? String, TabTerminalFake.wholeText)

    try XCTUnwrap(terminals.last).isReadable = false
    let unread = wire.request(id: 3, method: "get_tab_text", params: ["tabId": tab])
    XCTAssertEqual((unread?["error"] as? [String: Any])?["code"] as? Int, -32000, "読めない間の答え")
  }

  func testATerminalAskingToCloseClosesItsTabAsAProcessEndAndEndsAfterLeavingTheWindow() throws {
    let wc = try restore(tabCounts: [2])
    waitUntilEveryTabStarts()
    wc.session.select(1)
    XCTAssertTrue(terminals.allSatisfy(\.isInWindow), "前提: どのタブの画面もウィンドウに載っている")
    let asking = wc.current.tabs[0]
    let remaining = wc.current.tabs[1]
    setReportedState(asking, "idle", sessionId: "s-1")

    terminals[0].onEvent?(.closeRequested)

    XCTAssertEqual(wc.current.tabs.map(\.id), [remaining.id], "閉じるよう求めた端末のタブだけが閉じる")
    XCTAssertEqual(
      wc.sessionLog.lastEvent(sessionId: "s-1")?.closeOrigin, .process, "人が閉じたものとしては記録しない")
    XCTAssertEqual(terminals.map(\.ending), [.outOfWindow, nil])
  }

  func testRemovingAWorkspaceEndsAllItsTerminalsAfterTheyLeaveTheWindow() throws {
    let wc = try restore(tabCounts: [2, 1])
    wc.session.select(1)
    XCTAssertTrue(terminals[..<2].allSatisfy(\.isInWindow), "前提: 前面の workspace の画面がウィンドウに載っている")

    _ = try wc.session.controlRemoveWorkspace(workspaceId: wc.current.id).get()

    XCTAssertEqual(terminals.map(\.ending), [.outOfWindow, .outOfWindow, nil])
  }

  func testClosedTabsAndReplacedTerminalsReleaseTheirScreens() throws {
    let wc = try autoreleasepool {
      let wc = try restore(tabCounts: [2])
      waitUntilEveryTabStarts()
      return wc
    }
    weak var closedTab: WorkspaceTab?
    weak var closedScreen: SurfaceView?
    weak var lostScreen: SurfaceView?

    try autoreleasepool {
      wc.session.select(1)
      let tabs = wc.current.tabs
      closedTab = tabs[0]
      closedScreen = try XCTUnwrap(wc.surfaceView(of: tabs[0]), "前提: 表示したタブは画面を持つ")
      lostScreen = try XCTUnwrap(wc.surfaceView(of: tabs[1]), "前提: 表示したタブは画面を持つ")
      wc.session.closeTab(tabs[0], origin: .controlAPI)
      terminals[1].status = .lost
      tabTerminals.onLost?(false)
    }
    pumpMain(until: { lostScreen == nil && closedScreen == nil && closedTab == nil })

    XCTAssertNil(closedTab)
    XCTAssertNil(closedScreen)
    XCTAssertNil(lostScreen)
    XCTAssertNotNil(wc.surfaceView(of: wc.current.tabs[0]), "開き直したタブは新しい画面を持つ")
  }
}
