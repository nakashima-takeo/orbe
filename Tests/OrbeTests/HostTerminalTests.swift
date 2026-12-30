import AppKit
import OrbePaths
import OrbeTerminalCore
import OrbeTerminalWire
import OrbeTestSupport
import XCTest

@testable import Orbe

final class HostTerminalTests: OrbeTestCase {
  func testInputGivenBeforeTheScreenReturnsArrivesInTheFormTheProgramChose() throws {
    let host = try startTerminalHost()
    let id = host.newID()
    let peer = try host.peer()
    peer.send(
      .launch(
        .sh("stty raw -echo; printf '\\033[?2004hready'; head -c 18 | cat -v; read line"), as: id))
    peer.send(.requestScreen(size: HostedShell.size, encoding: .vt))
    pumpMain(until: { peer.text.contains("ready") }, "前提: プログラムが貼り付けの形を選ぶ")
    let terminal = terminal(id, in: terminals())
    reconnect(terminal, to: id)
    let surface = try terminal.openScreen()

    terminal.paste("pasted")

    pumpMain(
      until: { surface.readText(scrollback: true)?.contains("^[[200~pasted^[[201~") == true },
      "画面: \(surface.readText(scrollback: true) ?? "")")
  }

  func testATerminalWorksBeforeItIsShownAndShowsItsScreenInTheSizeItIsGiven() throws {
    _ = try startTerminalHost()
    let terminals = terminals()
    let terminal = terminal(TerminalID(1), in: terminals)
    let script = try caseFile(
      "script", "stty size; read line; echo \"got $line\"; read line; stty size; read line\n")
    terminal.start(TerminalLaunch(cwd: "/usr", command: "/bin/sh '\(script.path)'"))
    func hostText() -> String? {
      var text: String??
      terminal.readText(scrollback: true) { text = .some($0) }
      pumpMain(until: { text != nil }, "読み取りに答える")
      return text ?? nil
    }
    func typeLine(_ line: String) {
      terminal.paste(line)
      terminal.press(ControlKey.enter)
    }

    typeLine("typed")

    pumpMain(until: { hostText()?.contains("got typed") == true }, "起動する前の入力が届く")
    XCTAssertEqual(hostText()?.contains("24 80\n"), true, "起動した大きさ: \(hostText() ?? "")")
    XCTAssertTrue(terminals.needsConfirmQuit, "コマンドが動いている")

    let surface = try terminal.openScreen()

    pumpMain(until: { surface.readText(scrollback: true)?.contains("got typed") == true }, "画面が出る")
    let size = surface.gridSize
    typeLine("")
    pumpMain(
      until: {
        surface.readText(scrollback: true)?.contains("\n\(size.rows) \(size.columns)") == true
      }, "表示した大きさがシェルに届く: \(surface.readText(scrollback: true) ?? "")")
  }

  func testATerminalWithoutAScreenStartsInTheSizeLaidOutInAWindowNotShown() throws {
    _ = try startTerminalHost()
    let terminals = terminals()
    let window = holdUntilTestEnds(
      NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: .borderless,
        backing: .buffered, defer: true))
    window.isReleasedWhenClosed = false
    let content = try XCTUnwrap(window.contentView)
    let laidOut = SurfaceView(
      frame: content.bounds, terminal: terminal(TerminalID(1), in: terminals))
    content.addSubview(laidOut)
    let size = try XCTUnwrap(laidOut.surface).gridSize
    XCTAssertNotEqual(size.columns, 80)
    let hidden = terminal(TerminalID(2), in: terminals)
    let script = try caseFile("script", "stty size; read line\n")

    hidden.start(TerminalLaunch(cwd: "/usr", command: "/bin/sh '\(script.path)'"))

    var text: String?
    pumpMain(
      until: {
        hidden.readText(scrollback: true) { text = $0 }
        return text?.contains("\(size.rows) \(size.columns)") == true
      }, "レイアウトで決まった大きさで起動する: \(text ?? "")")
  }

  func testQuittingNeedsConfirmationUnlessAReconnectedShellWaitsAtItsPrompt() throws {
    let host = try startTerminalHost()
    let id = host.newID()
    let gate = TestScratch.caseDir.appendingPathComponent("gate")
    let peer = try host.peer()
    peer.send(
      .launch(
        .sh(
          """
          printf '\\033]133;A\\007ready> \\033]133;B\\007'
          until [ -e '\(gate.path)' ]; do sleep 0.1; done
          printf '\\033]133;C\\007running\\n'; read line
          """), as: id))
    pumpMain(until: { peer.isAttached }, "前提: シェルが起動する")
    let terminals = terminals()

    reconnect(terminal(id, in: terminals), to: id)

    XCTAssertTrue(terminals.needsConfirmQuit, "つながる前")
    pumpMain(until: { !terminals.needsConfirmQuit }, "プロンプトで待っている")
    try Data().write(to: gate)
    pumpMain(until: { terminals.needsConfirmQuit }, "コマンドが動いている")
  }

  func testALaunchIsRepeatedUntilTheOldShellEndsAndItsInputArrivesOnce() throws {
    let host = try startTerminalHost()
    let id = host.newID()
    let old = try host.peer()
    old.send(.launch(.sh("read line"), as: id))
    pumpMain(until: { old.isAttached }, "前提: 同じ番号のシェルが動いている")
    let script = TestScratch.caseDir.appendingPathComponent("script")
    let received = TestScratch.caseDir.appendingPathComponent("received")
    try """
    echo started >> '\(received.path)'
    read line; echo "$line" >> '\(received.path)'
    read line
    """.write(to: script, atomically: true, encoding: .utf8)
    let terminal = terminal(id, in: terminals())
    terminal.start(TerminalLaunch(cwd: "/usr", command: "/bin/sh '\(script.path)'"))
    _ = try terminal.openScreen()
    terminal.paste("typed")
    terminal.press(ControlKey.enter)
    pumpMain(until: { terminal.status == .preparing }, "前のシェルが終わるのを待つ")

    old.type("\n")

    var lines = ""
    pumpMain(
      until: {
        lines = (try? String(contentsOf: received, encoding: .utf8)) ?? ""
        return lines.contains("typed")
      }, timeout: ControlProcess.tabSettleTimeout, "入力が新しいシェルに届く")
    XCTAssertEqual(lines, "started\ntyped\n")
  }

  func testTheHostLearnsWhichTabAShellBelongsToWithoutAnsweringTheLaunch() throws {
    let tab = TabState.terminal(cwd: "/tmp", id: 1)
    let (host, wc) = try fakeHostAndWindow([
      WorkspaceState(name: "main", rootPath: "/tmp", activeTab: 0, tabs: [tab])
    ])

    var kept: [Data] = []
    pumpMain(
      until: {
        kept = host.terminals.flatMap(\.requests).compactMap { request in
          if case .keep(let value) = request { return value }
          return nil
        }
        return !kept.isEmpty
      }, "起動の応答を待たずに、どのタブのシェルかを表す値が届く")
    XCTAssertEqual(kept.map { KeptTab($0).tabId }, [wc.activeTab?.id])
  }

  func testHiddenTabsStartInTheSizeOfTheSelectedTerminalOfAWindowNotShown() throws {
    let (host, wc) = try fakeHostAndWindow([
      WorkspaceState(
        name: "main", rootPath: "/tmp", activeTab: 0,
        tabs: (1...3).map { TabState.terminal(cwd: "/tmp", id: $0) })
    ])

    pumpMain(until: { host.launchSizes.count == 3 }, "隠れたタブも起動する")

    let selected = try XCTUnwrap(wc.activeTab.flatMap(wc.surfaceView(of:))?.surface).gridSize
    XCTAssertNotEqual(selected.columns, 80)
    XCTAssertEqual(host.launchSizes, [selected, selected, selected])
    XCTAssertEqual(
      wc.current.tabs.map { wc.surfaceView(of: $0) != nil }, [true, false, false],
      "大きさが決まっていれば、隠れたタブの画面の部品は作らない")
  }

  func testATabStartsInTheSizeOfTheWindowBeforeAnyTerminalIsSelected() throws {
    let (host, wc) = try fakeHostAndWindow([
      WorkspaceState(name: "empty", rootPath: "/tmp", activeTab: 0, tabs: []),
      WorkspaceState(name: "background", rootPath: "/tmp", activeTab: 0, tabs: []),
    ])
    XCTAssertEqual(host.launchSizes, [])

    _ = try wc.session.controlSpawn(
      workspaceId: wc.workspaces[1].id, cwd: "/tmp", command: nil, openedByJob: false
    ).get()

    pumpMain(until: { host.launchSizes.count == 1 }, "背景のタブが起動する")
    XCTAssertEqual(wc.activeWorkspace, 0)
    wc.session.select(.tab(wc.workspaces[1].tabs[0]), inWorkspaceAt: 1)
    let selected = try XCTUnwrap(wc.activeTab.flatMap(wc.surfaceView(of:))?.surface).gridSize
    XCTAssertNotEqual(selected.columns, 80)
    XCTAssertEqual(host.launchSizes, [selected], "表示しても大きさが変わらない")
  }

  private func fakeHostAndWindow(
    _ workspaces: [WorkspaceState]
  ) throws -> (host: FakeTerminalHost, wc: WindowController) {
    let host = try FakeTerminalHost()
    addTeardownBlock { host.stop() }
    let file = WorkspacesFile(
      version: WorkspacePersistence.version, activeWorkspace: 0, workspaces: workspaces)
    try JSONEncoder().encode(file).write(to: workspacesFile())
    let terminals = terminals()
    leaveAtTeardown(terminals)
    return (host, WindowController(window: OrbeWindowFake(), terminals: terminals))
  }

  func testClosingATerminalBeforeItReconnectsEndsItsShell() throws {
    let host = try startTerminalHost()
    let id = host.newID()
    let peer = try host.peer()
    peer.send(.launch(.sh("read line"), as: id))
    pumpMain(until: { peer.isAttached }, "前提: シェルが起動する")
    let terminal = terminal(id, in: terminals())
    reconnect(terminal, to: id)

    terminal.close()

    let observer = try host.peer()
    pumpMain(until: { observer.runningTerminals().isEmpty }, "シェルが終わる")
  }

  func testARunningProgramIsToldTheAppearanceSwitchedLater() throws {
    let application = NSApplication.shared
    addTeardownBlock { application.appearance = nil }
    application.appearance = NSAppearance(named: .aqua)
    let host = try startTerminalHost()
    let id = host.newID()
    let probe = try TerminalProbe(named: "host")
    let peer = try host.peer()
    peer.send(.launch(.sh("exec \(probe.command)"), as: id))
    try probe.waitUntilReady()
    let terminal = terminal(id, in: terminals())
    reconnect(terminal, to: id)
    _ = try terminal.openScreen()
    func reply() throws -> String { try probe.ask("\u{1b}[?996n", typing: terminal.paste).reply }
    XCTAssertEqual(try reply(), "\u{1b}[?997;2n\u{1b}[0n", "ライト")

    application.appearance = NSAppearance(named: .darkAqua)

    var latest = ""
    let isDark = try waitUntil {
      latest = try reply()
      return latest == "\u{1b}[?997;1n\u{1b}[0n"
    }
    XCTAssertTrue(isDark, "ダークに切り替えた後の答え: \(latest.debugDescription)")
  }

  private func terminals() -> HostTerminals {
    let paths = TerminalHostPaths(stateDirectory: TestScratch.caseDir)
    let link = MainActor.assumeIsolated {
      TerminalHostLink(paths) { _ throws(TerminalHostLink.ConnectFailure) in throw .notBundled }
    }
    return HostTerminals(paths, link: link, hostState: .connected)
  }

  private func terminal(_ id: TerminalID, in terminals: HostTerminals) -> any TabTerminal {
    let terminal = terminals.makeTerminal(for: id.rawValue)
    addTeardownBlock { terminal.close() }
    return terminal
  }

  private func reconnect(_ terminal: any TabTerminal, to id: TerminalID) {
    terminal.reconnect(
      to: RunningTerminal(id: id, title: nil, workingDirectory: "/usr", kept: nil))
  }
}
