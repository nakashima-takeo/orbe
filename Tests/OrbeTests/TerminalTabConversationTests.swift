import Darwin
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 会話へ今、文字を貼って Enter してよいか（解けた待ちの続きから）を、本物の端末の前面のプロセスグループと
/// 報告者が属するグループで決めることと、休眠のタブを起こす再開に最初の入力を 1 度だけ添えること。
///
/// 壊れると何が起きるか: agent を Ctrl+Z で止めた・agent が終わった後のシェルや、tmux の今のペインのシェルに、
/// 外の人が書いた文面（確認の出力）が貼り付けられ、コマンドとして実行される。休眠のタブを起こすたびに、同じ起きたことが
/// 何度も届く。
final class TerminalTabConversationTests: OrbeTestCase {
  func testWakeInputIsAddedToTheResumeOnce() {
    var inputs: [String?] = []
    let tab = WorkspaceTab.alone(
      restoring: TabState(
        cwd: "/tmp", agent: AgentSession(command: "codex", sessionId: "s-1"), explicitTitle: nil),
      resumeSpawn: { _, input in
        inputs.append(input)
        return ("codex resume s-1", [:])
      })

    tab.terminalBody!.addWakeInput("レビューが付いた")
    tab.recordMaterializationStarted()
    tab.terminalBody!.addWakeInput("起きた後の入力")
    tab.recordMaterializationStarted()

    XCTAssertEqual(inputs, ["レビューが付いた"], "起こすときに 1 度だけ添える")
  }

  /// シェルで手で起こした agent（ここでは sleep）: 前面にいて動いている間だけ貼ってよく、Ctrl+Z で止めてシェルが前面に
  /// 戻った間・終わった後は貼らない。`fg` で戻せば、また貼ってよい。
  func testAgentStartedFromTheShellTakesInputOnlyWhileItIsTheRunningForeground() throws {
    let (controller, tab) = try openTab(TestIsolation.shell.path)
    defer { withExtendedLifetime(controller) {} }
    XCTAssertTrue(
      waitUntil(ControlProcess.tabSettleTimeout) {
        (tab.surface!.controlReadText(scrollback: true) ?? "").contains("$")
      }, "シェルのプロンプトが出ない")
    let shell = try foreground(tab)

    run(tab, "sleep 600")
    let agent = try foreground(tab, other: shell)
    tab.terminalBody!.applyReport(idle(ProcessGroup.terminalGroup(of: agent)))
    XCTAssertTrue(tab.terminalBody!.acceptsConversationInput, "前面で動いている agent")

    kill(-agent, SIGTSTP)
    XCTAssertTrue(waitUntil { tab.surface!.foregroundProcessGroup == shell }, "シェルが前面に戻る")
    XCTAssertFalse(tab.terminalBody!.acceptsConversationInput, "Ctrl+Z で止めた後の前面はシェル")

    run(tab, "fg")
    XCTAssertTrue(waitUntil { tab.terminalBody!.acceptsConversationInput }, "fg で戻せば、また貼ってよい")

    kill(-agent, SIGKILL)
    XCTAssertTrue(waitUntil { tab.surface!.foregroundProcessGroup == shell }, "シェルが前面に戻る")
    XCTAssertFalse(tab.terminalBody!.acceptsConversationInput, "agent が終わった後の前面はシェル")
  }

  /// タブのコマンドとして起こした agent（前面を取り返すシェルが無い）: 止まっている間は前面のままでも貼らない。
  func testStoppedAgentLaunchedAsTheTabCommandTakesNoInput() throws {
    let (controller, tab) = try openTab("/bin/sleep 600")
    defer { withExtendedLifetime(controller) {} }
    let agent = try foreground(tab)
    tab.terminalBody!.applyReport(
      AgentHookReport(
        agent: "claude", state: "done", sessionId: "s-1",
        reporterGroup: ProcessGroup.terminalGroup(of: agent)))
    XCTAssertTrue(tab.terminalBody!.acceptsConversationInput)

    kill(-agent, SIGSTOP)
    XCTAssertTrue(waitUntil { !ProcessGroup.isRunning(agent) }, "止まる")
    XCTAssertEqual(tab.surface!.foregroundProcessGroup, agent, "前提: 前面のまま")
    XCTAssertFalse(tab.terminalBody!.acceptsConversationInput)

    kill(-agent, SIGCONT)
    XCTAssertTrue(waitUntil { tab.terminalBody!.acceptsConversationInput }, "動き出せば、また貼ってよい")

    tab.terminalBody!.applyReport(
      AgentHookReport(
        agent: "claude", state: "working", sessionId: "s-1",
        reporterGroup: ProcessGroup.terminalGroup(of: agent)))
    XCTAssertFalse(tab.terminalBody!.acceptsConversationInput, "作業中は貼らない")
  }

  /// tmux の中の agent: 報告者は別の端末（tmux のペイン）に属し、タブの前面（tmux のクライアント）は動いていても報告者の
  /// グループではない。ここでは別のタブの前面のプロセスを報告者にする。
  func testReportFromAProcessOutsideTheForegroundGroupTakesNoInput() throws {
    let (controller, tab) = try openTab("/bin/sleep 600")
    defer { withExtendedLifetime(controller) {} }
    let client = try foreground(tab)
    let paneTabId = try controller.controlSpawn(
      workspaceId: nil, cwd: nil, command: "/bin/sleep 601"
    ).get()
    let pane = try foreground(try XCTUnwrap(controller.controlResolveTab(paneTabId)))

    tab.terminalBody!.applyReport(idle(ProcessGroup.terminalGroup(of: pane)))
    XCTAssertTrue(ProcessGroup.isRunning(client), "前提: 前面は動いている")
    XCTAssertFalse(tab.terminalBody!.acceptsConversationInput, "報告者が前面のグループに属さない")

    tab.terminalBody!.applyReport(idle(ProcessGroup.terminalGroup(of: client)))
    XCTAssertTrue(tab.terminalBody!.acceptsConversationInput, "前面の agent が報告し直せば貼ってよい")
  }

  /// 前面がシェルへ戻った後に届いた agent の報告は、シェルを agent として覚えない（シェルは報告者の祖先でも）。
  func testReportArrivingAfterTheShellRegainedTheForegroundTakesNoInput() throws {
    let (controller, tab) = try openTab(TestIsolation.shell.path)
    defer { withExtendedLifetime(controller) {} }
    XCTAssertTrue(
      waitUntil(ControlProcess.tabSettleTimeout) {
        (tab.surface!.controlReadText(scrollback: true) ?? "").contains("$")
      }, "シェルのプロンプトが出ない")
    let shell = try foreground(tab)
    run(tab, "sleep 600")
    let agent = try foreground(tab, other: shell)
    let reporter = ProcessGroup.terminalGroup(of: agent)
    kill(-agent, SIGTSTP)
    XCTAssertTrue(waitUntil { tab.surface!.foregroundProcessGroup == shell }, "シェルが前面に戻る")

    tab.terminalBody!.applyReport(idle(reporter))
    XCTAssertFalse(tab.terminalBody!.acceptsConversationInput)
    kill(-agent, SIGKILL)
  }

  /// hook を制御端末から切り離して（setsid で）起こしても、報告者から辿れば端末を持つ agent のグループに当たる。
  func testTerminalGroupWalksUpToTheProcessHoldingTheTerminal() throws {
    let (controller, tab) = try openTab(TestIsolation.shell.path)
    defer { withExtendedLifetime(controller) {} }
    XCTAssertTrue(
      waitUntil(ControlProcess.tabSettleTimeout) {
        (tab.surface!.controlReadText(scrollback: true) ?? "").contains("$")
      }, "シェルのプロンプトが出ない")
    let shell = try foreground(tab)
    let pidFile = TestScratch.caseDir.appendingPathComponent("hook.pid").path
    run(
      tab,
      "/bin/sh -c '/usr/bin/perl -MPOSIX -e \"POSIX::setsid(); sleep 600\" & echo $! > \(pidFile); wait'"
    )
    let agent = try foreground(tab, other: shell)
    var hook: pid_t = 0
    XCTAssertTrue(
      waitUntil(ControlProcess.tabSettleTimeout) {
        hook =
          (try? String(contentsOfFile: pidFile, encoding: .utf8))
          .flatMap { pid_t($0.trimmingCharacters(in: .whitespacesAndNewlines)) } ?? 0
        return hook > 0 && getsid(hook) == hook
      }, "切り離した hook が起きない")
    defer { kill(hook, SIGKILL) }

    XCTAssertEqual(ProcessGroup.terminalGroup(of: hook), agent)
    kill(-agent, SIGKILL)
  }

  func testProcessGroupIsRunningOnlyWhileItHasProcessesAndNoneIsStopped() throws {
    var attributes: posix_spawnattr_t?
    posix_spawnattr_init(&attributes)
    defer { posix_spawnattr_destroy(&attributes) }
    posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP))
    posix_spawnattr_setpgroup(&attributes, 0)
    var pid: pid_t = 0
    let argv: [UnsafeMutablePointer<CChar>?] = [strdup("/bin/sleep"), strdup("600"), nil]
    defer { argv.forEach { free($0) } }
    XCTAssertEqual(posix_spawn(&pid, "/bin/sleep", nil, &attributes, argv, environ), 0)

    XCTAssertTrue(ProcessGroup.isRunning(pid))
    kill(pid, SIGSTOP)
    var status: Int32 = 0
    waitpid(pid, &status, WUNTRACED)
    XCTAssertFalse(ProcessGroup.isRunning(pid), "止まったプロセスがいる")
    kill(pid, SIGCONT)
    XCTAssertTrue(waitUntil { ProcessGroup.isRunning(pid) })
    kill(pid, SIGKILL)
    waitpid(pid, &status, 0)
    XCTAssertFalse(ProcessGroup.isRunning(pid), "プロセスがいない")
  }

  // MARK: - 駆動

  private func idle(_ reporterGroup: pid_t?) -> AgentHookReport {
    AgentHookReport(agent: "claude", state: "idle", sessionId: "s-1", reporterGroup: reporterGroup)
  }

  /// 0 タブの workspace に `command` のタブを開く。タブ（surface と PTY）の寿命は controller が持つ。
  private func openTab(_ command: String) throws -> (WindowController, WorkspaceTab) {
    let fixture = WorkspacesFile(
      version: WorkspacePersistence.version, activeWorkspace: 0,
      workspaces: [WorkspaceState(name: "main", rootPath: "/tmp", activeTab: 0, tabs: [])])
    try JSONEncoder().encode(fixture).write(to: workspacesFile())
    let controller = WindowController()
    let tabId = try controller.controlSpawn(workspaceId: nil, cwd: nil, command: command).get()
    return (controller, try XCTUnwrap(controller.controlResolveTab(tabId)))
  }

  /// 端末の前面のプロセスグループ（`other` と違うものが現れるまで待つ）。
  private func foreground(_ tab: WorkspaceTab, other: pid_t? = nil) throws -> pid_t {
    var group: pid_t?
    _ = waitUntil(ControlProcess.tabSettleTimeout) {
      group = tab.surface!.foregroundProcessGroup
      return group != nil && group != other
    }
    return try XCTUnwrap(group.flatMap { $0 == other ? nil : $0 }, "前面のプロセスグループが取れない")
  }

  private func run(_ tab: WorkspaceTab, _ line: String) {
    tab.surface!.controlSendText(line)
    tab.surface!.controlSendKey(ControlKey.enter)
  }
}
