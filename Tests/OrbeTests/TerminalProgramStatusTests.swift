import OrbeTerminalWire
import OrbeTestSupport
import XCTest

@testable import Orbe

final class TerminalProgramStatusTests: OrbeTestCase {
  private static let approval = "approve Bash: rm -rf build"

  private static let script = """
    import base64, os, sys, tty
    tty.setraw(0)
    def osc7501(body):
        return b"\\x1b]7501;" + body + b"\\x1b\\\\"
    blocked = osc7501(b"state=blocked:kind=permission:app=claude-code:msg="
        + base64.b64encode(b"\(approval)"))
    working = osc7501(b"state=working:app=claude-code")
    full_reset = b"\\x1bc"
    command_started = b"\\x1b]133;C\\x07"
    command_finished = b"\\x1b]133;D;137\\x07"
    os.write(1, command_started + osc7501(b"?"))
    reply = b""
    while not reply.endswith(b"\\x1b\\\\"):
        reply += os.read(0, 4096)
    if not reply.startswith(b"\\x1b]7501;?"):
        sys.exit(1)
    os.write(1, b"READY\\r\\n")
    for output in [blocked, working, blocked, full_reset, blocked, command_finished]:
        os.read(0, 1)
        os.write(1, output)
    os.read(0, 1)
    """

  func testProgramThatSeesSupportReportsItsWaitToTheTab() throws {
    AppStatePersistence.save(AppStateFile(preferredLanguage: Language.ja.rawValue))
    let file = WorkspacesFile(
      version: WorkspacePersistence.version, activeWorkspace: 0,
      workspaces: [WorkspaceState(name: "main", rootPath: "/tmp", activeTab: 0, tabs: [])])
    try JSONEncoder().encode(file).write(to: workspacesFile())
    let controller = WindowController(window: OrbeWindow())
    let scriptURL = TestScratch.caseDir.appendingPathComponent("program-status.py")
    try Self.script.write(to: scriptURL, atomically: true, encoding: .utf8)
    let tabId = try controller.controlSpawn(
      workspaceId: nil, cwd: nil, command: "/usr/bin/python3 \(scriptURL.path)", openedByJob: false
    ).get()
    let tab = try XCTUnwrap(controller.controlResolveTab(tabId))
    let surface = try XCTUnwrap(controller.surfaceView(of: tab))
    pumpMain(
      until: {
        tab.screenText(scrollback: false).contains("READY")
          && surface.surface?.inputs.handling == .pass
      }, timeout: ControlProcess.tabSettleTimeout, "端末が対応の有無の問い合わせに答える")
    controller.deliverReport(
      tab: tab, report: AgentHookReport(agent: "claude", state: "working"))

    for (scene, state, message) in [
      ("承認画面が出る", "waiting", Self.approval), ("承認する", "working", nil),
      ("承認画面が出る", "waiting", Self.approval), ("端末を全リセットする", "idle", nil),
      ("承認画面が出る", "waiting", Self.approval), ("コマンドが終わってシェルに戻る", "idle", nil),
    ] {
      PhysicalKey.a.type(into: surface)

      pumpMain(until: { tab.agentState == state }, scene)
      XCTAssertEqual(tab.terminalBody!.agentReport?.message?.text, message, scene)
    }
  }
}
