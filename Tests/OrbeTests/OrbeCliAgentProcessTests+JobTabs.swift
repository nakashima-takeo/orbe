import OrbeSessionLog
import OrbeTestSupport
import XCTest

@testable import Orbe

extension OrbeCliAgentProcessTests {
  private func jobTabs(_ control: ControlProcess) -> Set<Int?> {
    let window = control.target
    let segments = window.workspaces.flatMap { window.tabStrip(of: $0).segments }
    return Set(segments.filter(\.isJob).flatMap(\.cells).map(\.tabId))
  }

  func testOrbAndMcpOpenJobTabsOnlyWithAMatchingJobSocket() throws {
    let control = try startControlProcess(workspaces: ["main"])
    let workspace = control.target.current.id.uuidString
    let matching = ControlProcess.enclosingEnv(jobWorkspace: workspace)
    let others = [ControlProcess.otherSocketPath, nil, ""].map { sock in
      var env = ["ORBE_JOB_WORKSPACE": workspace]
      env["ORBE_SOCK"] = sock
      return env
    }
    for (env, increase) in [(matching, 1)] + others.map({ ($0, 0) }) {
      var tabs = control.target.current.tabs.count
      var opened = jobTabs(control).count
      let outcome = control.orb(["tab", "new"], env: env)
      XCTAssertEqual(outcome.status, 0, outcome.stderr)
      XCTAssertEqual(control.target.current.tabs.count, tabs + 1, "orb \(env)")
      XCTAssertEqual(jobTabs(control).count, opened + increase, "orb \(env)")

      let bridge = try McpSession(env: ControlProcess.childEnv(env))
      defer { bridge.stop() }
      tabs = control.target.current.tabs.count
      opened = jobTabs(control).count
      _ = try bridge.call("spawn").json()
      XCTAssertEqual(control.target.current.tabs.count, tabs + 1, "orbe-mcp \(env)")
      XCTAssertEqual(jobTabs(control).count, opened + increase, "orbe-mcp \(env)")
    }
  }

  func testOnlyTabsOpenedFromAJobBecomeJobTabs() throws {
    _ = try stageFakeAgent("codex")
    let control = try startControlProcess(workspaces: ["main"])
    waitForDetection(control, "codex")
    let closed = "closed-1"
    control.target.sessionLog.record(
      SessionEvent(
        ts: Date(), kind: .closed(origin: .process, reason: nil, title: nil),
        workspace: .init(name: "main", rootPath: "/tmp"), cwd: "/tmp",
        agent: try XCTUnwrap(SessionEvent.Agent(command: "codex", sessionId: closed))))
    let inJob = ControlProcess.enclosingEnv(jobWorkspace: control.target.current.id.uuidString)

    for args in [
      ["tab", "new"], ["agent", "spawn", "codex"],
      ["agent", "resume", "codex", UUID().uuidString], ["session", "restore", closed],
      ["ws", "new", "infra", "--dir", "/tmp"],
    ] {
      let before = jobTabs(control).count
      let outcome = control.orb(args, env: inJob)
      XCTAssertEqual(outcome.status, 0, "\(args): \(outcome.stderr)")
      XCTAssertEqual(jobTabs(control).count, before + 1, "\(args)")
    }
    let opened = jobTabs(control)

    let count = control.target.workspaces.flatMap(\.tabs).count
    XCTAssertEqual(control.orb(["tab", "new"]).status, 0)
    XCTAssertFalse(control.mcpCall("spawn").isError)
    XCTAssertEqual(control.target.workspaces.flatMap(\.tabs).count, count + 2)
    XCTAssertEqual(jobTabs(control), opened, "ジョブの外から開いたタブ")
  }
}
