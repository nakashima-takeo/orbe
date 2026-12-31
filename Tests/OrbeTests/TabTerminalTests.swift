import Darwin
import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

final class TabTerminalTests: OrbeTestCase {
  private static let secondsBeyondLaunchFailure = 0.5

  override func setUp() {
    super.setUp()
    AppStatePersistence.save(AppStateFile(preferredLanguage: "ja"))
  }

  private func openWindow(others: [WorkspaceState] = []) throws -> WindowController {
    let file = WorkspacesFile(
      version: WorkspacePersistence.version, activeWorkspace: 0,
      workspaces: [WorkspaceState(name: "main", rootPath: "/tmp", activeTab: 0, tabs: [])] + others)
    try JSONEncoder().encode(file).write(to: workspacesFile())
    return WindowController(window: OrbeWindow())
  }

  private func waitForFirstOutput(of tab: WorkspaceTab, in wc: WindowController) {
    pumpMain(
      until: {
        !lastLine(of: tab).isEmpty && wc.surfaceView(of: tab)?.surface?.inputs.handling == .pass
      },
      timeout: ControlProcess.tabSettleTimeout, "端末に最初の出力が出て、入力を受ける")
  }

  private func openTab(command: String? = nil, in wc: WindowController) throws -> WorkspaceTab {
    let tabId = try wc.session.controlSpawn(
      workspaceId: nil, cwd: nil, command: command, openedByJob: false
    ).get()
    return try XCTUnwrap(wc.session.controlResolveTab(tabId))
  }

  private func openShell(in wc: WindowController) throws -> WorkspaceTab {
    let tab = try openTab(in: wc)
    waitForFirstOutput(of: tab, in: wc)
    return tab
  }

  private func openShell() throws -> (controller: WindowController, tabId: Int) {
    let wc = try openWindow()
    return (wc, try openShell(in: wc).id)
  }

  private func lastLine(of tab: WorkspaceTab) -> String {
    tab.screenText(scrollback: true).split(whereSeparator: \.isNewline)
      .map { $0.trimmingCharacters(in: .whitespaces) }.last { !$0.isEmpty } ?? ""
  }

  private func run(_ command: String, inTab tabId: Int, of wc: WindowController) throws {
    let terminal = try XCTUnwrap(wc.session.controlResolveTab(tabId)?.terminalBody).terminal
    terminal.paste(command)
    terminal.press(try XCTUnwrap(ControlKey.parse("enter")))
  }

  func testTitleAndFolderReportedByTheShellAppearInListTabs() throws {
    let (wc, tabId) = try openShell()
    let folder = TestScratch.caseDir.path

    try run(
      #"printf '\033]2;release notes\007\033]7;file://localhost\#(folder)\007'"#,
      inTab: tabId, of: wc)

    var row: [String: Any]?
    let isListed = try waitUntil {
      row = try wc.session.controlListTabs(workspaceId: nil).get().first {
        $0["tabId"] as? Int == tabId
      }
      return row?["title"] as? String == "release notes" && row?["cwd"] as? String == folder
    }
    XCTAssertTrue(isListed, "\(row ?? [:])")
  }

  func testATabInAMissingFolderKeepsItUntilItsProgramReportsWhereItRuns() throws {
    try useUserConfig("working-directory = home")
    let wc = try openWindow()
    let missing = TestScratch.caseDir.appendingPathComponent("missing").path
    let record = TestScratch.caseDir.appendingPathComponent("folder")
    let opened = try XCTUnwrap(wc.session.openTab(workspaceIndex: 0, cwd: missing))
    let tab = try XCTUnwrap(wc.session.controlResolveTab(opened.tabId))
    waitForFirstOutput(of: tab, in: wc)
    nextTurn()
    XCTAssertEqual(tab.cwd, missing)

    try run(
      #"printf %s "$PWD" > '\#(record.path)'; printf '\033]7;file://localhost%s\007' "$PWD""#,
      inTab: tab.id, of: wc)

    pumpMain(until: { tab.cwd != missing }, "プログラムの知らせが届く")
    XCTAssertEqual(tab.cwd, try String(contentsOf: record, encoding: .utf8))
  }

  func testATabNotOpenedYetHasNoScreenToRead() throws {
    let other = WorkspaceState(
      name: "other", rootPath: "/tmp", activeTab: 0, tabs: [.terminal(cwd: "/tmp", id: 1)])
    let wc = try openWindow(others: [other])
    let wire = ControlWire(target: nil)
    ControlServer.shared.connect(wc)
    defer { wire.teardown() }

    let response = wire.request(id: 1, method: "get_tab_text", params: ["tabId": 1])

    XCTAssertEqual(wc.session.controlResolveTab(1)?.activated, false, "前提: 開いていない")
    let error = response?["error"] as? [String: Any]
    XCTAssertEqual(error?["code"] as? Int, -32000)
    XCTAssertEqual(error?["message"] as? String, "tab is dormant (no screen)")
  }

  func testTheTabClosesWhenItsShellExits() throws {
    let (wc, tabId) = try openShell()

    try run("sleep \(Self.secondsBeyondLaunchFailure); exit", inTab: tabId, of: wc)

    pumpMain(until: { wc.session.controlResolveTab(tabId) == nil }, "シェルが終了したタブが閉じる")
  }

  func testATabAskedToCloseInsideASurfaceCallClosesAfterTheCallReturns() throws {
    let (wc, tabId) = try openShell()
    let tab = try XCTUnwrap(wc.session.controlResolveTab(tabId))
    let surface = try XCTUnwrap(wc.surfaceView(of: tab)?.surface)

    surface.performBinding("close_surface")

    XCTAssertNotNil(wc.session.controlResolveTab(tabId), "surface の処理の途中では閉じない")
    nextTurn()
    XCTAssertNil(wc.session.controlResolveTab(tabId), "surface の処理が終わった後に閉じる")
  }

  func testClosingTheTabEndsItsShell() throws {
    let (wc, tabId) = try openShell()
    let record = TestScratch.caseDir.appendingPathComponent("shell.pid")
    try run("echo $$ > '\(record.path)'", inTab: tabId, of: wc)
    var shell: pid_t?
    pumpMain(
      until: {
        guard let line = try? String(contentsOf: record, encoding: .utf8), line.hasSuffix("\n")
        else { return false }
        shell = pid_t(line.dropLast())
        return shell != nil
      }, "シェルのプロセス ID が書かれる")
    let pid = try XCTUnwrap(shell)
    XCTAssertEqual(kill(pid, 0), 0, "前提: シェルが動いている")

    _ = try wc.session.controlCloseTab(tabId: tabId).get()

    let hasEnded = waitUntil(ControlProcess.tabSettleTimeout) { kill(pid, 0) != 0 }
    XCTAssertTrue(hasEnded, "タブを閉じた後に、シェルが残っている")
    if !hasEnded { kill(pid, SIGKILL) }
  }

  func testATabOpenedWithACommandClosesWhenTheCommandEnds() throws {
    let wc = try openWindow()

    let tab = try openTab(command: "/bin/sleep \(Self.secondsBeyondLaunchFailure)", in: wc)

    pumpMain(
      until: { wc.session.controlResolveTab(tab.id) == nil },
      timeout: ControlProcess.tabSettleTimeout,
      "コマンドが終了したタブが閉じる")
  }

  func testATabWhoseCommandEndedStaysUntilAKeyIsPressed() throws {
    let untilTimeout = Int(ControlProcess.tabSettleTimeout * 1000)
    try assertStaysUntilAKeyIsPressed(
      afterRunning: "/usr/bin/true", under: "abnormal-command-exit-runtime = \(untilTimeout)")
    try assertStaysUntilAKeyIsPressed(
      afterRunning: "/bin/sleep \(Self.secondsBeyondLaunchFailure)",
      under: "wait-after-command = true")
  }

  private func assertStaysUntilAKeyIsPressed(
    afterRunning command: String, under setting: String,
    file: StaticString = #filePath, line: UInt = #line
  ) throws {
    try useUserConfig(setting)
    let wc = try openWindow()
    let tab = try openTab(command: command, in: wc)
    pumpMain(
      until: { tab.screenText(scrollback: false).contains("Press any key") },
      timeout: ControlProcess.tabSettleTimeout, "\(setting): 終了の案内が出る", file: file, line: line)
    nextTurn()
    XCTAssertNotNil(
      wc.session.controlResolveTab(tab.id), "\(setting): 打鍵の前にタブが閉じた", file: file, line: line)

    PhysicalKey.a.type(into: try XCTUnwrap(wc.surfaceView(of: tab)))

    pumpMain(
      until: { wc.session.controlResolveTab(tab.id) == nil }, "\(setting): 打鍵でタブが閉じる",
      file: file, line: line)
  }

  func testATitleInTheSettingsIsKeptOverTheProgramsTitleUntilAKeyBindingGivesAnother() throws {
    try useUserConfig("title = pinned\nkeybind = a=set_surface_title:given by key\n")
    let (wc, tabId) = try openShell()
    let tab = try XCTUnwrap(wc.session.controlResolveTab(tabId))
    let folder = TestScratch.caseDir.path

    try run(
      #"printf '\033]2;from the program\007\033]7;file://localhost\#(folder)\007'"#,
      inTab: tabId, of: wc)

    pumpMain(until: { tab.cwd == folder }, "プログラムからの通知が届く")
    XCTAssertEqual(tab.terminalBody!.title, "pinned")

    PhysicalKey.a.type(into: try XCTUnwrap(wc.surfaceView(of: tab)))

    pumpMain(
      until: { tab.terminalBody!.title == "given by key" },
      "キー割り当てで付けたタイトルになる（タイトル: \(tab.terminalBody!.title)）")
  }

  func testATitleGivenByAKeyBindingIsReplacedByTheProgramsNextTitle() throws {
    try useUserConfig(
      "keybind = a=set_surface_title:given to surface\nkeybind = shift+a=set_tab_title:given to tab\n"
    )
    let (wc, tabId) = try openShell()
    let tab = try XCTUnwrap(wc.session.controlResolveTab(tabId))

    for (key, given) in [(PhysicalKey.a, "given to surface"), (.shiftA, "given to tab")] {
      key.type(into: try XCTUnwrap(wc.surfaceView(of: tab)))
      pumpMain(
        until: { tab.terminalBody!.title == given },
        "キー割り当てで \(given) になる（タイトル: \(tab.terminalBody!.title)）")

      let next = "after \(given)"
      try run(#"printf '\033]2;\#(next)\007'"#, inTab: tabId, of: wc)
      pumpMain(
        until: { tab.terminalBody!.title == next },
        "プログラムの次のタイトルになる（タイトル: \(tab.terminalBody!.title)）")
    }
  }

  func testClearingTheScreenByShortcutAlsoDiscardsTheHistory() throws {
    let (wc, tabId) = try openShell()
    let tab = try XCTUnwrap(wc.session.controlResolveTab(tabId))
    try run(
      #"i=0; while [ $i -lt 200 ]; do echo "old $i"; i=$((i+1)); done; echo fin"ished""#,
      inTab: tabId, of: wc)
    pumpMain(
      until: { tab.screenText(scrollback: true).contains("finished") },
      "行を出し終える（最後の行: \(lastLine(of: tab))）")
    XCTAssertTrue(tab.screenText(scrollback: true).contains("old 0"), "前提: 流れた行が履歴に残っている")

    PhysicalKey.commandK.type(into: try XCTUnwrap(wc.surfaceView(of: tab)))

    pumpMain(until: { !tab.screenText(scrollback: true).contains("old") }, "履歴ごと消える")
  }

  func testResettingTheTerminalMakesGarbledOutputReadableAgain() throws {
    try useUserConfig("keybind = a=reset")
    let (wc, tabId) = try openShell()
    let tab = try XCTUnwrap(wc.session.controlResolveTab(tabId))
    try run(#"printf '\033(0'"#, inTab: tabId, of: wc)
    try run("echo a", inTab: tabId, of: wc)
    pumpMain(until: { tab.screenText(scrollback: false).contains("▒") }, "前提: 文字が罫線素片に化ける")

    PhysicalKey.a.type(into: try XCTUnwrap(wc.surfaceView(of: tab)))
    try run("echo readable", inTab: tabId, of: wc)

    pumpMain(until: { tab.screenText(scrollback: false).contains("readable") }, "リセットした後の出力が読める")
  }

  func testQuittingNeedsConfirmationOnlyWhileACommandIsRunning() throws {
    try useUserConfig("wait-after-command = true")
    let wc = try openWindow()
    let ended = try openTab(command: "/usr/bin/true", in: wc)
    pumpMain(
      until: { ended.screenText(scrollback: false).contains("Press any key") },
      timeout: ControlProcess.tabSettleTimeout, "前提: コマンドが終了した端末が残っている")
    let shell = try openShell(in: wc)
    try run(#"PS1=$(printf '\033]133;A\007ready> \033]133;B\007')"#, inTab: shell.id, of: wc)
    pumpMain(until: { lastLine(of: shell) == "ready>" }, "前提: プロンプトの印が付く")

    XCTAssertFalse(wc.terminals.needsConfirmQuit, "プロンプト待ちのシェルと、コマンドが終了した端末だけがある")

    try run(#"printf '\033]133;C\007running\n'; read _"#, inTab: shell.id, of: wc)
    pumpMain(until: { lastLine(of: shell) == "running" }, "前提: コマンドが動く")
    XCTAssertTrue(wc.terminals.needsConfirmQuit, "コマンドが動いている")

    try run("", inTab: shell.id, of: wc)
    pumpMain(until: { lastLine(of: shell) == "ready>" }, "前提: プロンプトへ戻る")
    XCTAssertFalse(wc.terminals.needsConfirmQuit, "コマンドが終わり、プロンプトへ戻っている")
  }
}
