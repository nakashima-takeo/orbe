import AppKit
import OrbeSessionLog
import OrbeTestSupport
import XCTest

@testable import Orbe

final class WindowControllerSessionLogTests: OrbeTestCase {
  private func restore(_ workspaces: [WorkspaceState], activeWorkspace: Int = 0) throws
    -> WindowController
  {
    let file = WorkspacesFile(
      version: WorkspacePersistence.version, activeWorkspace: activeWorkspace,
      workspaces: workspaces)
    try JSONEncoder().encode(file).write(to: workspacesFile())
    return WindowController()
  }

  private func plain(_ name: String, rootPath: String = "/tmp", tabs: Int = 1) -> WorkspaceState {
    WorkspaceState(
      name: name, rootPath: rootPath, activeTab: 0,
      tabs: (0..<tabs).map { _ in TabState(cwd: "/tmp", agent: nil, explicitTitle: nil) })
  }

  private func fileEvents() throws -> [SessionEvent] {
    try SessionLogReader.read(XCTUnwrap(AgentSessionLog.fileURL)).events
  }

  private func opened(_ sessionId: String, secondsAgo: TimeInterval) -> SessionEvent {
    SessionEvent(
      ts: Date().addingTimeInterval(-secondsAgo), kind: .opened,
      workspace: .init(name: "w", rootPath: "/tmp"), cwd: "/tmp",
      agent: .init(command: "claude", sessionId: sessionId))
  }

  func testReportAndGestureCloseWriteOpenedThenClosedWithWorkspaceAndCwd() throws {
    let wc = try restore([plain("main", rootPath: "/tmp/root", tabs: 2)])
    let tab = try XCTUnwrap(wc.current.tabs.first)
    tab.surface!.currentPwd = "/tmp/root/src"

    wc.controlReportAgent(
      tab: tab, report: AgentHookReport(agent: "claude", state: "idle", sessionId: "s-1"))
    wc.closeTab(tab, origin: .gesture)

    let events = try fileEvents()
    XCTAssertEqual(
      events.map(\.kind),
      [
        .opened,
        .closed(
          origin: .gesture, reason: nil,
          title: TabTitle.derive(pwd: "/tmp/root/src", root: "/tmp/root")),
      ], "closed には閉じた時点の表示タイトル（ここでは cwd の派生）が載り、opened には載らない")
    XCTAssertEqual(
      events.map(\.workspace),
      Array(repeating: .init(name: "main", rootPath: "/tmp/root"), count: 2))
    XCTAssertEqual(events.map(\.cwd), ["/tmp/root/src", "/tmp/root/src"])
    XCTAssertEqual(
      events.map(\.agent), Array(repeating: .init(command: "claude", sessionId: "s-1"), count: 2))
    XCTAssertEqual(wc.sessionLog.events, events, "メモリとファイルは同じものを見る")

    let named = try XCTUnwrap(wc.current.tabs.first)
    named.explicitTitle = "release notes"
    wc.controlReportAgent(
      tab: named, report: AgentHookReport(agent: "claude", state: "idle", sessionId: "s-2"))
    wc.closeTab(named, origin: .gesture)
    XCTAssertEqual(try fileEvents().last?.closeTitle, "release notes", "人が付けた名前はそのまま載る")
  }

  func testRemoveWorkspaceViaControlClosesAsControlAPI() throws {
    let wc = try restore([plain("main"), plain("doomed")])
    let tab = try XCTUnwrap(wc.workspaces[1].tabs.first)
    tab.terminalBody!.applyReport(AgentHookReport(agent: "codex", state: "idle", sessionId: "c-1"))
    let doomedId = wc.workspaces[1].id

    guard case .success = wc.controlRemoveWorkspace(workspaceId: doomedId) else {
      return XCTFail("remove_workspace は success")
    }

    XCTAssertEqual(wc.sessionLog.lastEvent(sessionId: "c-1")?.closeOrigin, .controlAPI)
    XCTAssertEqual(wc.sessionLog.lastEvent(sessionId: "c-1")?.workspace.name, "doomed")
  }

  func testClosingATabWhoseIdentityAlreadyEndedWritesNothing() throws {
    let wc = try restore([plain("main", tabs: 2)])
    let tab = try XCTUnwrap(wc.current.tabs.first)
    wc.controlReportAgent(
      tab: tab, report: AgentHookReport(agent: "claude", state: "idle", sessionId: "s-1"))
    wc.controlReportAgent(
      tab: tab,
      report: AgentHookReport(
        agent: "claude", state: "clear", sessionId: nil, message: nil, reason: "clear"))
    XCTAssertEqual(try fileEvents().count, 2)

    wc.closeTab(tab, origin: .gesture)
    XCTAssertEqual(try fileEvents().count, 2, "終わった同一性のタブを閉じても行は増えない")
    XCTAssertEqual(try fileEvents().last?.closeReason, "clear", "hook の reason が載る")
  }

  func testRestoringDormantTicketsWritesNothingUntilTheyWake() throws {
    let ticket = TabState(
      cwd: "/tmp", agent: AgentSession(command: "claude", sessionId: "d-1"), explicitTitle: nil)
    let unknown = TabState(
      cwd: "/tmp", agent: AgentSession(command: "unknown", sessionId: "u-1"), explicitTitle: nil)
    _ = try stageFakeAgent("claude")
    let wc = try restore(
      [
        WorkspaceState(name: "main", rootPath: "/tmp", activeTab: 0, tabs: [ticket, unknown]),
        plain("bg"),
      ], activeWorkspace: 1)
    XCTAssertEqual(try fileEvents(), [], "復元では書かない（休眠チケットを足すだけ）")

    wc.switchWorkspace(to: 0)
    XCTAssertEqual(wc.sessionLog.lastEvent(sessionId: "d-1")?.kind, .opened, "resume が解けたら opened")
    nextTurn()
    XCTAssertEqual(
      wc.sessionLog.lastEvent(sessionId: "u-1")?.closeOrigin, .unresolved,
      "resume を解決できなければ unresolved で終わる")
  }

  func testDeletingAWorkspaceFromThePaletteClosesAsGesture() throws {
    let wc = try restore([plain("main"), plain("doomed")])
    let tab = try XCTUnwrap(wc.workspaces[1].tabs.first)
    tab.terminalBody!.applyReport(AgentHookReport(agent: "claude", state: "idle", sessionId: "g-1"))

    wc.showWorkspacePalette()
    try XCTUnwrap(wc.model.workspacePalette).onClose?(1)

    XCTAssertEqual(wc.regularWorkspaces.map(\.name), ["main"])
    XCTAssertEqual(
      wc.sessionLog.lastEvent(sessionId: "g-1")?.closeOrigin, .gesture,
      "パレットからの削除は人の操作＝gesture")
  }

  func testUnwritableLogDoesNotStopTabOperations() throws {
    let dead = TestScratch.caseDir
      .appendingPathComponent("missing", isDirectory: true)
      .appendingPathComponent("agent-sessions.jsonl")
    AgentSessionLog.fileURLOverride = dead
    let wc = try restore([plain("main", tabs: 2)])
    let tab = try XCTUnwrap(wc.current.tabs.first)

    wc.controlReportAgent(
      tab: tab, report: AgentHookReport(agent: "claude", state: "idle", sessionId: "s-1"))
    wc.closeTab(tab, origin: .gesture)

    XCTAssertEqual(wc.current.tabs.count, 1, "書けなくてもタブは閉じる")
    XCTAssertFalse(FileManager.default.fileExists(atPath: dead.path))
    XCTAssertEqual(
      wc.sessionLog.events.map(\.closeOrigin), [nil, .gesture], "メモリの記録は続く")
    wc.showClosedAgentsPalette()
    XCTAssertEqual(
      wc.model.closedAgentsPalette?.items.map(\.anchorKey), ["terminal:s-1"], "⇧⌘T はメモリから出せる")
  }

  func testInitPrunesOldRowsAndRewritesAtomically() throws {
    let url = try XCTUnwrap(AgentSessionLog.fileURL)
    let old = opened("old", secondsAgo: 40 * 86400)
    let recent = opened("recent", secondsAgo: 60)
    try SessionLogWriter.append(old, to: url)
    try SessionLogWriter.append(recent, to: url)
    try FileManager.default.setAttributes(
      [.modificationDate: Date(timeIntervalSinceNow: -3600)], ofItemAtPath: url.path)
    let before =
      try FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date

    let log = AgentSessionLog()

    XCTAssertNotEqual(
      try FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date,
      before,
      "落とす行が在れば、初期化の中で書き直す。"
        + "これが待たずに成り立たなくなれば、testInitWithoutChangesDoesNotRewrite の確かめる時点も成り立たない")
    XCTAssertEqual(log.events, [recent])
    XCTAssertEqual(try SessionLogReader.read(url).events, [recent], "30 日より古い行はファイルからも落ちる")
    let siblings = try FileManager.default.contentsOfDirectory(
      atPath: url.deletingLastPathComponent().path)
    XCTAssertFalse(
      siblings.contains { $0.hasPrefix(url.lastPathComponent + ".tmp") }, "一時ファイルを残さない")
  }

  func testInitWithoutChangesDoesNotRewrite() throws {
    let url = try XCTUnwrap(AgentSessionLog.fileURL)
    let recent = opened("recent", secondsAgo: 60)
    try SessionLogWriter.append(recent, to: url)
    try FileManager.default.setAttributes(
      [.modificationDate: Date(timeIntervalSinceNow: -3600)], ofItemAtPath: url.path)
    let before =
      try FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date

    _ = AgentSessionLog()

    let after =
      try FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date
    XCTAssertEqual(before, after, "落ちるものが無ければ書き直さない")
  }

  func testInitKeepsPrunedEventsInMemoryWhenRewriteFails() throws {
    let url = try XCTUnwrap(AgentSessionLog.fileURL)
    let old = opened("old", secondsAgo: 40 * 86400)
    let recent = opened("recent", secondsAgo: 60)
    try SessionLogWriter.append(old, to: url)
    try SessionLogWriter.append(recent, to: url)

    let dir = url.deletingLastPathComponent()
    let fm = FileManager.default
    try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: dir.path)
    let probe = dir.appendingPathComponent("probe")
    if (try? Data().write(to: probe)) != nil {
      try? fm.removeItem(at: probe)
      throw XCTSkip("ディレクトリ権限が効かない環境（root 等）では書き直し失敗を作れない")
    }

    let log = AgentSessionLog()

    XCTAssertEqual(log.events, [recent], "書き直せなくてもメモリは剪定結果を持つ")
    XCTAssertEqual(try SessionLogReader.read(url).events, [old, recent], "ファイルは手つかず")
  }

  func testUnsafeSessionIdsAreExcludedFromLogMemoryClosedAgentsPaletteAndDormantCounts() throws {
    let url = try XCTUnwrap(AgentSessionLog.fileURL)
    let badLine = """
      {"ts":"\(SessionEvent.iso8601(Date().addingTimeInterval(-30)))","event":"closed",\
      "origin":"process","workspace":{"name":"main","rootPath":"/tmp"},"cwd":"/tmp",\
      "agent":{"command":"agy","sessionId":"--dangerously-skip-permissions"}}\n
      """
    try Data(badLine.utf8).write(to: url)

    let badTab = TabState(
      cwd: "/tmp",
      agent: AgentSession(command: "agy", sessionId: "--dangerously-skip-permissions"),
      explicitTitle: nil)
    let wc = try restore([
      WorkspaceState(name: "main", rootPath: "/tmp", activeTab: 0, tabs: [badTab]),
      WorkspaceState(name: "bg", rootPath: "/tmp/bg", activeTab: 0, tabs: [badTab]),
    ])

    XCTAssertTrue(wc.sessionLog.events.isEmpty, "ファイル内の不正 sessionId 行は読み飛ばす")
    XCTAssertEqual(wc.workspaces[1].dormantAgentCount(), 0, "背景の不正 sessionId タブも休眠計上しない")
    wc.sessionLog.record(opened("--dangerously-skip-permissions", secondsAgo: 5))
    XCTAssertTrue(wc.sessionLog.events.isEmpty, "record でも不正 sessionId は記録しない")

    wc.showClosedAgentsPalette()
    XCTAssertEqual(wc.model.closedAgentsPalette?.items, [], "閉じたエージェント一覧を汚染しない")
    wc.dismissPalette()
    wc.showTabAddMenu()
    XCTAssertEqual(wc.model.tabAddMenu?.canResumeSession, false, "タブ追加メニューの再開導線も無効のまま")
  }
}
