import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

final class SessionControllerControlTests: OrbeTestCase {
  private var tabTerminals = TabTerminalsFake()
  private var session: SessionController?
  private var wire: ControlWire?
  private var lastRequest = 0

  override func setUp() {
    super.setUp()
    AppStatePersistence.save(
      AppStateFile(cachedShellPath: "/usr/bin:/bin", preferredLanguage: "ja"))
    tabTerminals = TabTerminalsFake()
  }

  override func tearDown() {
    wire?.teardown()
    wire = nil
    session = nil
    super.tearDown()
  }

  private func serve(_ workspaces: [WorkspaceState]) -> SessionController {
    XCTAssertTrue(
      WorkspacePersistence.save(
        WorkspacesFile(
          version: WorkspacePersistence.version, activeWorkspace: 0, workspaces: workspaces)))
    let session = SessionController(terminals: tabTerminals)
    session.start()
    wire = ControlWire(target: nil)
    ControlServer.shared.target = session
    self.session = session
    return session
  }

  private func workspace(_ name: String, tabs ids: [Int], id: UUID = UUID()) -> WorkspaceState {
    WorkspaceState(
      name: name, rootPath: "/tmp", activeTab: 0,
      tabs: ids.map { .terminal(cwd: "/tmp", id: $0) }, id: id)
  }

  private func terminal(_ tabId: Int) -> TabTerminalFake? {
    tabTerminals.made.last { $0.tabId == tabId }
  }

  private func send(_ method: String, _ params: [String: Any] = [:]) {
    lastRequest += 1
    wire?.send(["jsonrpc": "2.0", "id": lastRequest, "method": method, "params": params])
  }

  private func nextResult(file: StaticString = #filePath, line: UInt = #line) throws
    -> [String: Any]
  {
    let response = wire?.nextResponse(file: file, line: line)
    return try XCTUnwrap(
      response?["result"] as? [String: Any], "\(response ?? [:])", file: file, line: line)
  }

  @discardableResult
  private func call(
    _ method: String, _ params: [String: Any] = [:],
    file: StaticString = #filePath, line: UInt = #line
  ) throws -> [String: Any] {
    send(method, params)
    return try nextResult(file: file, line: line)
  }

  private func rows(_ method: String, _ key: String) throws -> [[String: Any]] {
    try XCTUnwrap(call(method)[key] as? [[String: Any]])
  }

  private func tabIds(selectedOnly: Bool = false) throws -> [Int] {
    try rows("list_tabs", "tabs").filter { !selectedOnly || $0["active"] as? Bool == true }
      .compactMap { $0["tabId"] as? Int }
  }

  private func activeWorkspace() throws -> UUID? {
    try rows("list_workspaces", "workspaces").first { $0["active"] as? Bool == true }
      .flatMap { workspaceUUID($0["id"]) }
  }

  func testTabsAreOperatedWithoutAWindow() throws {
    _ = serve([workspace("main", tabs: [1])])

    let opened = try XCTUnwrap(
      call("spawn", ["cwd": "/tmp", "command": "make", "select": false])["tabId"] as? Int)
    XCTAssertEqual(terminal(opened)?.launches.map(\.command), ["make"])
    XCTAssertEqual(try tabIds(), [1, opened])
    XCTAssertEqual(try tabIds(selectedOnly: true), [1])

    try call("send_text", ["tabId": opened, "text": "ls"])
    try call("send_key", ["tabId": opened, "key": "enter"])
    XCTAssertEqual(terminal(opened)?.inputs, [.text("ls"), .key(ControlKey.enter)])
    XCTAssertEqual(
      try call("get_tab_text", ["tabId": opened])["text"] as? String, TabTerminalFake.visibleText)

    send("wait_for_event", ["tabId": opened, "kinds": ["title"]])
    wire?.barrier()
    terminal(opened)?.onEvent?(.title("building"))
    XCTAssertEqual(
      (try nextResult()["event"] as? [String: Any])?["value"] as? String, "building")

    try call("close_tab", ["tabId": opened])
    XCTAssertEqual(terminal(opened)?.ending, .outOfWindow)
    XCTAssertEqual(try tabIds(), [1])
  }

  func testWorkspacesAndSettingsAreChangedWithoutAWindow() throws {
    let main = UUID()
    _ = serve([workspace("main", tabs: [1], id: main)])

    let id = try XCTUnwrap(
      call("create_workspace", ["name": "web", "rootPath": "/tmp"])["workspaceId"] as? String)
    XCTAssertEqual(try activeWorkspace()?.uuidString, id)
    try call("rename_workspace", ["workspaceId": id, "name": "site"])
    try call("set_workspace_root", ["workspaceId": id, "rootPath": "/private/tmp"])
    let row = try rows("list_workspaces", "workspaces").first { $0["id"] as? String == id }
    XCTAssertEqual(row?["name"] as? String, "site")
    XCTAssertEqual(row?["rootPath"] as? String, "/private/tmp")

    try call(
      "config_set", ["key": "font-size", "value": 21, "scope": "workspace", "workspaceId": id])
    let setting = try rows("config_list", "settings").first { $0["key"] as? String == "font-size" }
    XCTAssertEqual(setting?["value"] as? Int, 21)
    XCTAssertEqual(setting?["scope"] as? String, "workspace")

    try call("remove_workspace", ["workspaceId": id])
    XCTAssertEqual(try activeWorkspace(), main)
  }

  func testAgentsAreStartedPromptedAndRestoredWithoutAWindow() throws {
    let session = serve([workspace("main", tabs: [1])])
    try call(
      "config_set", ["key": "agent-command-claude", "value": "WEB=1 claude", "scope": "global"])
    XCTAssertEqual(
      try rows("list_agents", "agents").compactMap { $0["command"] as? String }, ["claude"])

    send("spawn_agent", ["command": "claude"])
    pumpMain(until: { session.current.tabs.count == 2 }, "エージェントのタブが開かない")
    let tab = try XCTUnwrap(session.activeTab)
    XCTAssertEqual(
      terminal(tab.id)?.launches.map(\.command), [#"/bin/sh -c -- 'WEB=1 claude "$@"' _"#])
    setReportedState(tab, "idle", sessionId: "s-1")
    XCTAssertEqual(try nextResult()["ready"] as? Bool, true)

    send("prompt_agent", ["tabId": tab.id, "text": "hi"])
    pumpMain(until: { terminal(tab.id)?.inputs.count == 2 }, "依頼が端末に届かない")
    setReportedState(tab, "working", sessionId: "s-1")
    setReportedState(tab, "done", sessionId: "s-1")
    XCTAssertEqual(try nextResult()["state"] as? String, "done")
    XCTAssertEqual(
      try call("resume_agent", ["command": "claude", "sessionId": "s-1"])["tabId"] as? Int, tab.id)

    try call("close_tab", ["tabId": tab.id])
    let restored = try XCTUnwrap(
      (call("restore_sessions", ["sessionIds": ["s-1"]])["results"] as? [[String: Any]])?.first)
    XCTAssertEqual(restored["status"] as? String, "restored")
    XCTAssertEqual(try tabIds(), [1, try XCTUnwrap(restored["tabId"] as? Int)])
  }

  func testResumeAgentContinuesAClosedSessionInANewTabWithoutAWindow() throws {
    let session = serve([workspace("main", tabs: [1])])
    try call(
      "config_set", ["key": "agent-command-claude", "value": "WEB=1 claude", "scope": "global"])

    send("resume_agent", ["command": "claude", "sessionId": "s-1", "cwd": "/tmp"])
    pumpMain(until: { session.current.tabs.count == 2 }, "再開するタブが開かない")
    let tab = try XCTUnwrap(session.activeTab)
    let command = try XCTUnwrap(terminal(tab.id)?.launches.first?.command)
    XCTAssertTrue(command.contains("WEB=1 claude") && command.contains("--resume s-1"), command)

    setReportedState(tab, "idle", sessionId: "s-1")
    let resumed = try nextResult()
    XCTAssertEqual(resumed["tabId"] as? Int, tab.id)
    XCTAssertEqual(resumed["ready"] as? Bool, true)
  }

  func testATabChosenWithoutAWindowIsShownByTheNextWindow() throws {
    let web = UUID()
    let session = serve([
      workspace("main", tabs: [1, 2]), workspace("web", tabs: [3, 4], id: web),
    ])

    try call("focus_tab", ["tabId": 2])
    try call("activate_workspace", ["workspaceId": web.uuidString])
    XCTAssertEqual(try activeWorkspace(), web)
    XCTAssertEqual(try tabIds(selectedOnly: true), [2, 3])
    let opened = try XCTUnwrap(call("spawn", ["cwd": "/tmp"])["tabId"] as? Int)
    XCTAssertEqual(try tabIds(selectedOnly: true), [2, opened])
    try call("focus_tab", ["tabId": 4])

    XCTAssertTrue(session.flushSave())
    MainActor.assumeIsolated { session.harnessRuntime.finalizeForTermination() }
    let wc = WindowController(terminals: TabTerminalsFake())
    XCTAssertEqual(wc.current.id, web)
    XCTAssertEqual(wc.activeTab?.id, 4)
    XCTAssertEqual(wc.store.screen.selectedTab(in: wc.workspaces[0])?.id, 2)
  }

  func testHarnessSettingsAreReadAndChangedWithoutAWindow() throws {
    _ = serve([workspace("main", tabs: [1])])
    let candidate = ["cli": "codex", "model": "fake-large"]

    XCTAssertEqual(try call("harness_status")["targetPath"] as? String, "/tmp")
    try call("harness_plugin_set", ["plugin": "kit", "enabled": false, "scope": "global"])
    XCTAssertNotNil(try call("harness_plugin_list")["plugins"])
    XCTAssertNotNil(try call("harness_agent_list")["agents"])
    try call("harness_priority_set", ["chain": [candidate]])
    try call("harness_priority_note_set", candidate.merging(["note": "実装"]) { $1 })
    XCTAssertEqual(
      try call("harness_priority_list")["chain"] as? [[String: String]],
      [candidate.merging(["note": "実装"]) { $1 }])
    XCTAssertEqual(try rows("harness_trust_list", "repositories").count, 0)
    XCTAssertEqual(
      try call("harness_trust_revoke", ["path": "/gone/project"])["revoked"] as? Bool, false)
  }

  func testVerbsThatNeedTheScreenAreRefusedWithoutAWindow() throws {
    _ = serve([workspace("main", tabs: [1])])
    let requests: [(method: String, params: [String: Any])] = [
      ("open_file", ["tabId": 1, "path": "/tmp/a.txt"]),
      ("open_diff", ["tabId": 1, "path": "/tmp/a.txt", "kind": "staged"]),
      ("completion_accept", ["tabId": 1]),
    ]

    for (id, request) in requests.enumerated() {
      let response = wire?.request(id: id, method: request.method, params: request.params)
      let error = response?["error"] as? [String: Any]
      XCTAssertEqual(error?["code"] as? Int, -32000, request.method)
      XCTAssertEqual(error?["message"] as? String, "no window", request.method)
    }
    send("completion_update", ["tabId": 1, "buffer": "git ", "cursor": 4])
    send("completion_end", ["tabId": 1])
    wire?.barrier()
  }
}
