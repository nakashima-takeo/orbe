import GhosttyKit
import OrbeTerminalCore
import OrbeTerminalWire
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HostConnectionTests {
  private static let otherCommit = "ffffffff"

  func testTheHostAndTheScreenUseTheSameGhostty() throws {
    let commit = try XCTUnwrap(TerminalSettings.ghosttyCommit)
    let peer = try startTerminalHost().peer()

    pumpMain(until: { !peer.messages.isEmpty }, "名乗りが届く")

    XCTAssertEqual(
      peer.messages,
      [.hello(ghosttyCommit: commit, executable: ExecutableIdentity.ofThisProcess())])
  }

  func testAReconnectedScreenContinuesWithoutGapsOrRepeats() throws {
    let host = try startTerminalHost()
    let rounds = 3
    let linesPerRound = 2000
    let lines = ["ready"] + (1...rounds * linesPerRound).map { "line \($0)" }
    for commit in [TerminalSettings.ghosttyCommit, Self.otherCommit] {
      let id = host.newID()
      let name = commit ?? ""
      let readKey = "dd bs=1 count=1 of=/dev/null 2>/dev/null"
      var relay = try relay(to: host, commit: commit)
      var screen = connectedScreen(relay.screenEnd)
      try screen.launch(
        .sh(
          """
          stty raw -echo; printf '\\033[?2004hready\\r\\n'; i=0
          while [ $i -lt \(rounds * linesPerRound) ]; do
            [ $((i % \(linesPerRound))) = 0 ] && \(readKey)
            i=$((i + 1)); printf 'line %d\\r\\n' $i
          done
          \(readKey); printf 'last \\033[3'; \(readKey); printf '1mred\\r\\n'
          head -c 18 | cat -v; \(readKey)
          """), as: id)
      try screen.show()
      screen.waitForText("ready")
      func reconnect(typing key: String, onceShown text: String) throws {
        let previous = screen
        relay.reportScreenShown()
        relay = try self.relay(to: host, commit: commit)
        screen = connectedScreen(relay.screenEnd)
        try screen.show()
        previous.type(key)
        previous.waitForText(text)
        screen.open(id)
        pumpMain(until: { previous.events.last == .disconnected }, "\(name): 前の接続が切れる")
        previous.close()
      }
      func expectShown(_ expected: [String]) {
        screen.waitForText(expected.last ?? "")
        let shown = screen.text.components(separatedBy: "\n")
        let firstDifference = zip(shown, expected).first { $0 != $1 }
        XCTAssertNil(firstDifference.map { "\($0)" }, "\(name): 最初に違う行（画面、出力）")
      }

      for round in 1...rounds {
        try reconnect(typing: ".", onceShown: "line \((round - 1) * linesPerRound + 1)")
        expectShown(Array(lines.prefix(round * linesPerRound + 1)))
      }
      try reconnect(typing: ".", onceShown: "last")
      screen.waitForText("last")
      screen.type(".")
      screen.waitForText("last red")
      screen.surface?.paste("pasted")
      expectShown(lines + ["last red", "^[[200~pasted^[[201~"])
    }
  }

  func testAScreenWhoseSnapshotCannotBeReadIsShownFromAnotherForm() throws {
    let host = try startTerminalHost()
    let relay = try relay(
      to: host, commit: TerminalSettings.ghosttyCommit, breaksSnapshots: true)
    let screen = connectedScreen(relay.screenEnd)
    try screen.launch(
      .sh("stty -echo; echo line1; echo line2; printf '\\033]2;ready\\007'; read line"),
      as: host.newID())
    pumpMain(until: { screen.events.contains(.title("ready")) }, "前提: 画面を求める前に出力し終える")

    try screen.show()

    pumpMain(until: { screen.text == "line1\nline2" }, "画面: \(screen.text.debugDescription)")
  }

  func testOnlyAScreenThatWasShownIsGivenAgainToTheNextConnection() throws {
    let host = try startTerminalHost()
    let id = host.newID()
    let readKey = "dd bs=1 count=1 of=/dev/null 2>/dev/null"
    let unshown = try host.peer()
    unshown.send(
      .launch(
        .sh(
          """
          stty raw -echo; printf '\\033[?2004h\\033]2;title\\007unshown\\r\\n'; \(readKey)
          printf 'next\\r\\n'; head -c 18 | cat -v; printf '\\r\\n'; \(readKey)
          printf 'last\\r\\n'; \(readKey)
          """), as: id))
    unshown.send(.requestScreen(size: nil, encoding: .vt))
    unshown.waitForText("unshown")

    let relay = try relay(to: host, commit: TerminalSettings.ghosttyCommit)
    let shown = connectedScreen(relay.screenEnd)
    shown.open(id)
    pumpMain(until: { unshown.isClosed }, "映し終える前に、次の接続へ引き継がれる")
    try shown.show()
    shown.type(".")
    shown.waitForText("next")
    shown.surface?.paste("pasted")
    shown.waitForText("^[[200~pasted^[[201~")
    XCTAssertFalse(shown.text.contains("unshown"), "映し終える前に引き継がれた画面: \(shown.text)")
    XCTAssertTrue(shown.events.contains(.title("title")), "\(shown.events)")
    pumpMain(until: { relay.requests.contains(.screenShown) }, "映し終えたことを伝える")
    shown.type(".")
    shown.waitForText("last")
    shown.close()

    let reopened = connectedScreen(try host.connect())
    reopened.open(id)
    try reopened.show()
    reopened.waitForText("last")
    XCTAssertTrue(reopened.text.contains("next"), "映し終えた画面: \(reopened.text)")
  }

  func testAScreenNotShownYetIsKeptWhenTheScreenSideLeaves() throws {
    let host = try startTerminalHost()
    let id = host.newID()
    let leaving = try host.peer()
    leaving.send(.launch(.sh("echo unshown; read line"), as: id))
    leaving.send(.requestScreen(size: nil, encoding: .vt))
    leaving.waitForText("unshown")

    leaving.send(.leave)
    leaving.send(.requestScreen(size: nil, encoding: .vt))
    leaving.send(.open(id))
    pumpMain(until: { !leaving.unsupportedKinds.isEmpty }, "それまでの要求を、端末ホストが受け取る")
    leaving.close()

    let next = try host.peer()
    next.send(.open(id))
    next.send(.requestScreen(size: nil, encoding: .vt))
    next.waitForText("unshown")
  }

  func testAScreenIsNotShiftedByTheSizeItIsShownIn() throws {
    let host = try startTerminalHost()
    for commit in [TerminalSettings.ghosttyCommit, Self.otherCommit] {
      for (awaitsSize, isResizedWhileWaiting) in [(true, false), (true, true), (false, true)] {
        let name =
          "\(commit ?? "") 大きさを待つ:\(awaitsSize) 画面を待つ間の大きさの変更:\(isResizedWhileWaiting)"
        let id = host.newID()
        let first = connectedScreen(try host.connect())
        try first.launch(
          .sh(
            """
            stty -echo; for i in 1 2 3 4 5; do echo line$i; done; printf '\\033]2;ready\\007'
            read line; printf next; read line
            """), as: id)
        pumpMain(until: { first.events.contains(.title("ready")) }, name)

        let relay = try relay(to: host, commit: commit)
        let screen = connectedScreen(relay.screenEnd)
        screen.open(id)
        pumpMain(until: { !screen.events.isEmpty }, name)
        if isResizedWhileWaiting { relay.hold() }
        try screen.startSurface(awaitsSize: awaitsSize)
        if awaitsSize { screen.resize() }
        if isResizedWhileWaiting {
          pumpMain(until: { relay.requests.last?.isScreenRequest == true }, "\(name): 画面を求める")
          screen.resize(width: 1000, height: 700)
          pumpMain(until: { relay.requests.last?.isScreenRequest == false }, "\(name): 大きさが変わる")
          relay.release()
        }
        screen.waitForText("line5")
        screen.type("\n")

        let expected = "line1\nline2\nline3\nline4\nline5\nnext"
        pumpMain(until: { screen.text == expected }, "\(name): \(screen.text.debugDescription)")
      }
    }
  }

  func testEverythingSentBeforeClosingReachesTheShell() throws {
    let host = try startTerminalHost()
    for isAttachedFirst in [false, true] {
      let name = "結び付いてから閉じる: \(isAttachedFirst)"
      let id = host.newID()
      let file = TestScratch.caseDir.appendingPathComponent("received-\(id.rawValue)")
      func waitUntilAttached(_ screen: ConnectedScreen) {
        if isAttachedFirst { pumpMain(until: { !screen.events.isEmpty }, name) }
      }

      let first = connectedScreen(try host.connect())
      try first.launch(
        .sh(
          """
          read first; read last
          echo "$$ $first $last" > '\(file.path).writing'
          mv '\(file.path).writing' '\(file.path)'
          read line
          """), as: id)
      waitUntilAttached(first)
      first.type("first\n")
      first.type("last\n")
      first.close()
      pumpMain(until: { FileManager.default.fileExists(atPath: file.path) }, "\(name): 入力が届く")
      let received = try String(contentsOf: file, encoding: .utf8).split(
        separator: " ", maxSplits: 1)
      let shell = try XCTUnwrap(received.first.flatMap { pid_t($0) }, name)
      XCTAssertEqual(received.last, "first last\n", name)

      let second = connectedScreen(try host.connect())
      second.open(id)
      waitUntilAttached(second)
      second.connection.stop()
      second.close()
      pumpMain(until: { kill(shell, 0) != 0 }, "\(name): シェルが終わる")
    }
  }

  func testTheHostReportsTheTitleAndFolderAndTheSurfaceStaysSilent() throws {
    try useUserConfig("abnormal-command-exit-runtime = 0\n")
    let host = try startTerminalHost()
    let id = host.newID()
    let folder = try folderWithEscapedCharacters()
    let first = connectedScreen(try host.connect())
    try first.launch(
      .sh(
        """
        stty -echo; printf '\\033]2;before\\007'; read line
        printf '\\033]2;after\\007\\033]7;file://localhost/usr\\007'; read line
        """, in: folder), as: id)
    pumpMain(until: { first.events.contains(.title("before")) }, "\(first.events)")

    let screen = connectedScreen(try host.connect())
    screen.open(id)
    let current: [HostTerminalConnection.Event] = [.title("before"), .workingDirectory("")]
    pumpMain(
      until: { current.allSatisfy(screen.events.contains) }, "画面を求める前: \(screen.events)")
    try screen.show()
    pumpMain(until: { screen.surfaceFolder == folder }, "相対パスのリンクの基準になるフォルダー")
    screen.type("\n")
    let changed: [HostTerminalConnection.Event] = [.title("after"), .workingDirectory("/usr")]
    pumpMain(until: { screen.events.suffix(2) == changed[...] }, "\(screen.events)")
    screen.type("\n")
    pumpMain(until: { !screen.surfaceEvents.isEmpty }, "surface が終わる")

    let isClosing = screen.surfaceEvents.map {
      if case .closeRequested = $0 { true } else { false }
    }
    XCTAssertEqual(isClosing, [true], "\(screen.surfaceEvents)")
  }

  func testTheEndIsReportedOnceAfterTheLastScreenIsShown() throws {
    let host = try startTerminalHost()
    let endsAtOnce = ShellLaunch.sh("echo LAST; exit 7")

    let shown = connectedScreen(try host.connect())
    try shown.launch(.sh("read line; echo LAST; exit 7"), as: host.newID())
    try shown.show()
    pumpMain(until: { !shown.events.isEmpty }, "起動する")
    shown.type("\n")
    pumpMain(until: { !shown.exits.isEmpty }, "表示中の終了")
    XCTAssertTrue(shown.textAtExit?.contains("LAST") == true, "表示中: \(shown.textAtExit ?? "")")

    let relay = try relay(to: host, commit: TerminalSettings.ghosttyCommit)
    let waiting = connectedScreen(relay.screenEnd)
    try waiting.startSurface()
    try waiting.launch(endsAtOnce, as: host.newID())
    pumpMain(until: { waiting.hasReceivedExit }, "大きさの決まる前に終わる")
    waiting.resize()
    pumpMain(until: { !waiting.exits.isEmpty }, "後から求めた画面の終了")
    XCTAssertTrue(
      waiting.textAtExit?.contains("LAST") == true, "大きさの決まる前: \(waiting.textAtExit ?? "")")

    let lostRelay = try self.relay(to: host, commit: TerminalSettings.ghosttyCommit)
    let lost = connectedScreen(lostRelay.screenEnd)
    try lost.startSurface()
    try lost.launch(endsAtOnce, as: host.newID())
    pumpMain(until: { lost.hasReceivedExit }, "画面の届く前に終わる")
    lostRelay.close()
    pumpMain(until: { !lost.exits.isEmpty }, "画面の届かない終了")

    let hidden = connectedScreen(
      try self.relay(to: host, commit: TerminalSettings.ghosttyCommit).screenEnd)
    try hidden.startSurface()
    try hidden.launch(endsAtOnce, as: host.newID())
    pumpMain(until: { hidden.hasReceivedExit }, "表示をやめる前に終わる")
    hidden.stopScreen()
    pumpMain(until: { !hidden.exits.isEmpty }, "表示をやめた端末の終了")

    let unshown = connectedScreen(try host.connect())
    try unshown.launch(endsAtOnce, as: host.newID())
    pumpMain(until: { !unshown.exits.isEmpty }, "画面を表示しない端末の終了")

    for screen in [shown, waiting, lost, hidden, unshown] {
      XCTAssertEqual(screen.exits.map(\.status), [.code(7)])
      XCTAssertFalse(screen.events.contains(.disconnected))
    }
  }

  func testAScreenIsReleasedWhileItsOutputWaitsForMain() throws {
    let host = try startTerminalHost()
    let written = TestScratch.caseDir.appendingPathComponent("written")
    let screen = ConnectedScreen(try host.connect())
    try screen.launch(
      .sh(
        """
        stty -echo; echo ready; read line
        for i in $(seq 1000); do printf '\\033]2;title %d\\007' $i; done
        touch '\(written.path)'; read line
        """), as: host.newID())
    try screen.show()
    screen.waitForText("ready")
    screen.type("\n")
    XCTAssertTrue(
      sleepUntil(10) { FileManager.default.fileExists(atPath: written.path) },
      "main が通知を受け取らない間に、シェルが書き終える")
    weak let surface = screen.surface

    screen.close()

    pumpMain(until: { surface == nil }, "surface が解放される")
  }

  func testClearingAndResettingTheScreenAlsoChangeTheCopyInTheHost() throws {
    let host = try startTerminalHost()
    let screen = connectedScreen(try host.connect())
    try screen.launch(
      .sh(
        """
        stty -echo; for i in $(seq 100); do echo "行 $i"; done; printf '\\033(0'
        while read line; do echo "$line"; done
        """), as: host.newID())
    try screen.show()
    screen.waitForText("行 100")
    let texts = [true, false].map(screen.textInHost)
    XCTAssertEqual(texts.map { $0.contains("行 1\n") }, [true, false], "履歴を含むときと、含まないとき")

    screen.surface?.performBinding("clear_screen")
    pumpMain(until: { !screen.textInHost(scrollback: true).contains("行") }, "履歴ごと消える")

    screen.type("a\n")
    pumpMain(until: { screen.textInHost(scrollback: true).contains("▒") }, "前提: 文字が罫線素片に化ける")
    screen.surface?.performBinding("reset")
    pumpMain(until: { !screen.textInHost(scrollback: true).contains("▒") }, "リセットで消える")
    screen.type("a\n")
    pumpMain(until: { screen.textInHost(scrollback: true).contains("a") }, "リセットした後の出力が読める")
  }

  func testReopeningChangesTheTerminalOnlyWhenTheSettingsDiffer() throws {
    let host = try startTerminalHost()
    let id = host.newID()
    let probe = try TerminalProbe(named: "host")
    let first = connectedScreen(try host.connect())
    try first.launch(.sh("exec \(probe.command)"), as: id)
    try probe.waitUntilReady()
    _ = try probe.ask("\u{1b}[?12l", typing: first.type)
    let blinkQuery = "\u{1b}[?12$p"
    let colorQuery = "\u{1b}]10;?\u{7}"

    let same = connectedScreen(try host.connect())
    same.open(id)
    let kept = try probe.ask(blinkQuery, typing: same.type)
    XCTAssertEqual(kept.reply, "\u{1b}[?12;2$y\u{1b}[0n", "同じ設定")

    var settings = HostedShell.settings(.dark)
    settings.foreground = .init(red: 1, green: 2, blue: 3)
    let changed = connectedScreen(try host.connect())
    changed.open(id, settings: settings)
    let color = try probe.ask(colorQuery, typing: changed.type)
    XCTAssertEqual(color.reply, "\u{1b}]10;rgb:0101/0202/0303\u{7}\u{1b}[0n", "違う設定")
  }
}

extension ScreenMessage {
  fileprivate var isScreenRequest: Bool {
    if case .requestScreen = self { return true }
    return false
  }
}

extension ConnectedScreen {
  fileprivate var surfaceFolder: String? {
    let folder = ghostty_surface_inherited_config(surface?.ptr, GHOSTTY_SURFACE_CONTEXT_TAB)
      .working_directory
    return folder.map { String(cString: $0) }
  }
}
