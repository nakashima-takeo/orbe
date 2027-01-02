import AppKit
import Carbon.HIToolbox
import GhosttyKit
import OrbePaths
import OrbeTerminalCore
import OrbeTerminalWire
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeTerminalHost

final class ViewOnlyScreenTests: OrbeTestCase {
  private static let printsInput =
    "while :; do dd bs=1 count=1 2>/dev/null | od -An -tx1 | tr -d ' \\n'; printf ,; done"
  private static let ready = "stty raw -echo; printf 'ready>'; " + printsInput
  private static let promptAfterKey =
    "stty raw -echo; printf 'ready>'; dd bs=1 count=1 2>/dev/null;"
    + " printf '\\033]133;A\\007$ \\033]133;B\\007'; " + printsInput

  override func setUpWithError() throws {
    try super.setUpWithError()
    try stageCuratedDefaults()
    try stageViewOnlyConfig()
  }

  func testAViewOnlyScreenHasTheRowsAndColumnsOfTheTerminalInsideItsOwnBounds() throws {
    let (main, viewer) = try screens(Self.ready)
    let size = try XCTUnwrap(main.surface).gridSize

    for (width, height) in [(900, 700), (1600, 300), (400, 1200), (2400, 1800)]
      as [(UInt32, UInt32)]
    {
      viewer.layOut(width: width, height: height)

      let fitted = ghostty_surface_size(viewer.surface?.ptr)
      XCTAssertEqual(
        [fitted.columns, fitted.rows], [size.columns, size.rows], "\(width)x\(height)")
      XCTAssertLessThanOrEqual(fitted.width_px, width)
      XCTAssertLessThanOrEqual(fitted.height_px, height)
      XCTAssertLessThanOrEqual(fitted.cell_width_px, size.cellWidth)
    }
    viewer.waitForText("ready>")
  }

  func testAKeystrokeTakesControlAndReachesTheShell() throws {
    let host = try startTerminalHost()
    for (input, expected) in try [
      (.committedText("a"), "61,"), (key(kVK_Return, "\r", 0x0D), "0d,"),
      (key(kVK_LeftArrow, "", 0xF702, GHOSTTY_MODS_SUPER), "01,"),
    ] as [(SurfaceKeyInput, String)] {
      let (main, viewer) = try screens(Self.ready, on: host)
      XCTAssertTrue(try XCTUnwrap(viewer.surface).isViewOnly)

      viewer.surface?.send(input, action: GHOSTTY_ACTION_PRESS, composing: false)

      viewer.waitForText("ready>" + expected)
      pumpMain(until: { viewer.surface?.isViewOnly == false }, "追加の画面が操作中になる")
      pumpMain(until: { main.surface?.isViewOnly == true }, "主の画面が見ているだけになる")
      main.waitForText("ready>" + expected)
      pumpMain(
        until: { main.surface?.gridSize.columns == viewer.surface?.gridSize.columns },
        "主の画面が、追加の画面の大きさに合う")
    }
  }

  func testBothScreensShowTheSameTerminalAfterTakingControlFromEachOther() throws {
    let (main, viewer) = try screens(
      """
      stty raw -echo; for i in $(seq 40); do printf '%03d:%0150d\\r\\n' $i 0; done
      printf '>'; cat
      """)
    let press = { (screen: ConnectedScreen, text: String) in
      screen.surface?.send(.committedText(text), action: GHOSTTY_ACTION_PRESS, composing: false)
    }
    let cells = { (screen: ConnectedScreen) in
      screen.surface.map { [$0.gridSize.columns, $0.gridSize.rows] }
    }
    let usual = cells(main)

    for _ in 1...10 {
      for (screen, other, text) in [(viewer, main, "v"), (main, viewer, "m")] {
        let previous = cells(other)
        press(screen, text)
        pumpMain(
          until: { cells(other) != previous && cells(other) == cells(screen) }, "打った側の大きさに合う")
      }
    }
    for _ in 1...30 {
      press(viewer, "v")
      press(main, "m")
    }

    for text in ["v", "m"] {
      pumpMain(
        until: {
          [main, viewer].allSatisfy { $0.text.components(separatedBy: text).count - 1 == 40 }
        }, "\(text): \(main.text.suffix(200))")
    }
    // どちらが最後に引き継いだかを決める。決めないと、途中の大きさで揃った瞬間を、最後とみなす。
    press(main, ".")
    pumpMain(
      until: {
        let hosted = main.textInHost(scrollback: false)
        return hosted.contains(".")
          && [main, viewer].allSatisfy {
            cells($0) == usual && $0.surface?.readText(scrollback: false) == hosted
          }
      }, "主の画面の大きさで、端末ホストと同じ内容になる")
  }

  func testClearingAViewOnlyScreenSendsOneFormFeedAndDoesNotTakeControl() throws {
    let (main, viewer) = try screens(Self.promptAfterKey)
    main.type(".")
    viewer.waitForText("$")

    viewer.surface?.send(
      try key(kVK_ANSI_K, "k", 0x6B, GHOSTTY_MODS_SUPER), action: GHOSTTY_ACTION_PRESS,
      composing: false)
    main.waitForText("0c,")
    main.type(".")

    main.waitForText("2e,")
    viewer.waitForText("2e,")
    XCTAssertEqual(main.text.components(separatedBy: "0c,").count, 2, main.text)
    XCTAssertEqual(viewer.surface?.isViewOnly, true)
    XCTAssertEqual(main.surface?.isViewOnly, false)
  }

  func testAMouseReportBeforeAKeystrokeThatWritesNothingDoesNotTakeControl() throws {
    let (main, viewer) = try screens(
      "stty raw -echo; printf '\\033[?1000h\\033[?1006hready>'; " + Self.printsInput)
    let surface = try XCTUnwrap(viewer.surface)
    ghostty_surface_mouse_pos(surface.ptr, 20, 20, GHOSTTY_MODS_NONE)

    surface.sendMouseButton(GHOSTTY_MOUSE_PRESS, GHOSTTY_MOUSE_LEFT, mods: GHOSTTY_MODS_NONE)
    surface.send(
      try key(kVK_Home, "", 0xF729, GHOSTTY_MODS_SUPER), action: GHOSTTY_ACTION_PRESS,
      composing: false)

    main.waitForText("ready>1b,5b,3c,30,3b,")
    main.type(".")
    viewer.waitForText("2e,")
    XCTAssertTrue(surface.isViewOnly)
  }

  func testControlReturnsToTheMainScreenInItsUsualSize() throws {
    let (main, viewer) = try screens(Self.ready)
    let usual = try XCTUnwrap(main.surface).gridSize
    viewer.surface?.send(.committedText("a"), action: GHOSTTY_ACTION_PRESS, composing: false)
    pumpMain(until: { main.surface?.gridSize.columns != usual.columns }, "主の画面が合わせる")

    main.surface?.send(.committedText("b"), action: GHOSTTY_ACTION_PRESS, composing: false)

    pumpMain(until: { main.surface?.isViewOnly == false }, "主の画面が操作中に戻る")
    XCTAssertEqual(main.surface?.gridSize, usual)
    main.waitForText("ready>61,62,")
    viewer.waitForText("ready>61,62,")
    pumpMain(until: { viewer.surface?.gridSize.columns == usual.columns }, "追加の画面が合わせる")
  }

  func testTheMainScreenTakesVacantControlWhenItIsShown() throws {
    let host = try startTerminalHost()
    let (main, viewer) = try screens(
      "stty -echo; echo ready; while read line; do echo \"$line $(stty size)\"; done", on: host)
    let usual = try XCTUnwrap(main.surface).gridSize
    viewer.surface?.send(.committedText("a"), action: GHOSTTY_ACTION_PRESS, composing: false)
    pumpMain(until: { main.surface?.gridSize.columns != usual.columns }, "主の画面が合わせる")
    try waitForMainScreen(of: TerminalID(1), on: host, until: \.receivesOutput)

    viewer.close()
    pumpMain(until: { main.surface?.screen.isControlVacant == true }, "操作中の側がいなくなる")
    XCTAssertNotEqual(main.surface?.gridSize, usual)
    main.surface?.setVisible(true)

    pumpMain(until: { main.surface?.isViewOnly == false }, "主の画面が操作中になる")
    XCTAssertEqual(main.surface?.gridSize, usual)
    let hosted = try host.server.terminal(TerminalID(1))
    pumpMain(until: { hosted.queue.sync { hosted.screen.size } == usual }, "端末がふだんの大きさに戻る")
    main.type("\n")
    main.waitForText("a \(usual.rows) \(usual.columns)")
  }

  func testAMainScreenThatReconnectsInControlReturnsToItsUsualSize() throws {
    let host = try startTerminalHost()
    let id = host.newID()
    let peer = try host.peer()
    peer.send(.launch(.sh(Self.ready), as: id))
    pumpMain(until: { peer.isAttached }, "シェルが起動する")
    let terminal = mainTerminal(id)
    let main = try terminal.openScreen()
    pumpMain(until: { main.readText(scrollback: true)?.contains("ready>") == true }, "主の画面に出る")
    let usual = main.gridSize
    let viewer = try viewer(of: id, on: host)
    viewer.surface?.send(.committedText("a"), action: GHOSTTY_ACTION_PRESS, composing: false)
    pumpMain(until: { main.gridSize.columns != usual.columns }, "主の画面が合わせる")
    // 映し終える前に接続が替わると、端末ホストは画面の中身を捨てる。
    try waitForMainScreen(of: id, on: host) { $0.receivesOutput && !$0.awaitsScreenShown }

    viewer.close()
    let another = try host.peer()
    another.send(.open(id))
    pumpMain(until: { another.isAttached }, "ほかの接続が主の画面になる")
    another.close()

    pumpMain(until: { !main.isViewOnly }, "つなぎ直した主の画面が操作中になる")
    XCTAssertEqual(main.gridSize, usual)
    main.send(.committedText("b"), action: GHOSTTY_ACTION_PRESS, composing: false)
    pumpMain(
      until: { main.readText(scrollback: true)?.contains("ready>61,62,") == true },
      "画面: \(main.readText(scrollback: true) ?? "")")
  }

  func testAnAdditionalScreenGetsTheHistoryAfterTheFirstScreen() throws {
    let (_, viewer) = try screens("stty -echo; seq 1 500; printf ready; read line")
    viewer.waitForText("498\n499\n500\nready")
    pumpMain(until: { viewer.text.hasPrefix("1\n2\n3\n") }, "履歴: \(viewer.text.prefix(200))")
  }

  func testAClipboardWriteIsTakenOnlyFromTheScreenInControl() throws {
    let (main, viewer) = try screens(
      "stty raw -echo; printf ready; dd bs=1 count=1 2>/dev/null;"
        + " printf '\\033]52;c;Zmlyc3Q=\\007done'; read line")
    viewer.waitForText("ready")
    let count = Ghostty.pasteboard.changeCount

    main.type("\r")

    main.waitForText("done")
    viewer.waitForText("done")
    pumpMain(until: { Ghostty.pasteboard.string(forType: .string) == "first" }, "主の画面が写す")
    Ghostty.shared.tick()
    XCTAssertEqual(Ghostty.pasteboard.changeCount, count + 1)
  }

  func testAScreenThatIsTheOnlyOneKeepsItsConfig() throws {
    let host = try startTerminalHost()
    let main = connectedScreen(try host.connect())
    try main.launch(.sh(Self.ready), as: host.newID())
    try main.show()
    main.waitForText("ready>")

    main.surface?.send(.committedText("a"), action: GHOSTTY_ACTION_PRESS, composing: false)

    main.waitForText("ready>61,")
    XCTAssertNil(Ghostty.shared.viewOnlyConfig)
    XCTAssertEqual(main.surface?.isViewOnly, false)
  }

  private func screens(
    _ script: String, on host: TestTerminalHost? = nil
  ) throws -> (main: ConnectedScreen, viewer: ConnectedScreen) {
    let host = try host ?? startTerminalHost()
    let id = host.newID()
    let main = connectedScreen(try host.connect())
    try main.launch(.sh(script), as: id)
    try main.show()
    pumpMain(until: { main.events.contains(.attached) }, "シェルが起動する")
    pumpMain(until: { !main.text.isEmpty }, "主の画面に出る")
    return (main, try viewer(of: id, on: host))
  }

  private func viewer(of id: TerminalID, on host: TestTerminalHost) throws -> ConnectedScreen {
    let viewer = connectedScreen(try host.connect())
    viewer.view(id, name: "別の画面")
    try viewer.startSurface()
    viewer.layOut(width: 900, height: 700)
    pumpMain(until: { !viewer.text.isEmpty }, "追加の画面に出る")
    return viewer
  }

  private func waitForMainScreen(
    of id: TerminalID, on host: TestTerminalHost,
    until condition: @escaping (TerminalViewer) -> Bool
  ) throws {
    let terminal = try host.server.terminal(id)
    pumpMain(
      until: { terminal.queue.sync { terminal.viewers.main.map(condition) == true } },
      "端末ホストが主の画面に送り終える")
  }

  private func mainTerminal(_ id: TerminalID) -> any TabTerminal {
    let paths = TerminalHostPaths(stateDirectory: TestScratch.caseDir)
    let link = MainActor.assumeIsolated {
      TerminalHostLink(paths) { _ throws(TerminalHostLink.ConnectFailure) in throw .notBundled }
    }
    let terminal = HostTerminals(paths, link: link, hostState: .connected)
      .makeTerminal(for: id.rawValue)
    addTeardownBlock { terminal.close() }
    terminal.reconnect(
      to: RunningTerminal(id: id, title: nil, workingDirectory: "/usr", kept: nil))
    return terminal
  }

  private func key(
    _ code: Int, _ text: String, _ codepoint: UInt32,
    _ mods: ghostty_input_mods_e = GHOSTTY_MODS_NONE
  ) throws -> SurfaceKeyInput {
    SurfaceKeyInput(
      keycode: UInt32(code), text: text, unshiftedCodepoint: codepoint, mods: mods,
      consumedMods: GHOSTTY_MODS_NONE)
  }
}
