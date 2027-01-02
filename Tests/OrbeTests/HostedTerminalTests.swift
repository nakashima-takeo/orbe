import OrbeTerminalCore
import OrbeTerminalWire
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeTerminalHost

final class HostedTerminalTests: OrbeTestCase {
  private final class SilentReceiver: TerminalReceiver {
    func receive(_ update: HostedTerminal.Update) {}
  }

  override func setUpWithError() throws {
    try super.setUpWithError()
    _ = Ghostty.shared
  }

  func testTheEndOfAShellIsReportedOnceAfterItsLastOutput() throws {
    struct Ending {
      let name: String
      let launch: ShellLaunch
      let status: ShellExit.Status
      var lastText = ""
    }
    let reportLast = #"printf '\033]2;last\007'"#
    let endings = [
      Ending(
        name: "大量の出力の直後に終わる", launch: .sh("seq 1 5000; \(reportLast); exit 7"),
        status: .code(7), lastText: "4999\n5000"),
      Ending(
        name: "シグナルで終わる", launch: .sh("\(reportLast); kill -KILL $$"), status: .signal(SIGKILL)),
      Ending(
        name: "作業フォルダーが無い", launch: .sh(reportLast, in: "/no/such/folder"), status: .code(0)),
    ]
    for ending in endings {
      let name = ending.name
      let clock = ContinuousClock()
      let startedAt = clock.now
      let shell = try host(ending.launch)

      shell.waitForExit()
      let elapsed = clock.now - startedAt
      shell.terminal.stop()
      shell.type("ignored")
      let finalText = shell.text()

      let exit = try XCTUnwrap(shell.exits.first, name)
      XCTAssertEqual(shell.reported, [.title("last"), .exited(exit)], name)
      XCTAssertEqual(exit.status, ending.status, name)
      XCTAssertTrue(exit.runtime > .zero && exit.runtime < elapsed, "\(name): \(exit.runtime)")
      XCTAssertTrue(finalText.hasSuffix(ending.lastText), "\(name): \(finalText.suffix(100))")
    }
  }

  func testTheLastOutputIsKeptWhenItIsReadLate() throws {
    let input = TestScratch.caseDir.appendingPathComponent("input")
    XCTAssertEqual(mkfifo(input.path, 0o600), 0)
    let writer = try FileHandle(forUpdating: input)
    let resume = DispatchSemaphore(value: 0)
    defer { resume.signal() }
    let shell = try host(.program(["/usr/bin/head", "-n", "1", input.path]))

    shell.terminal.readText(scrollback: true) { _ in resume.wait() }
    try writer.write(contentsOf: Data("last\n".utf8))
    // macOS が未読の出力を捨てるのは、シェルが終わった約 0.6 秒後。
    XCTAssertTrue(holds(for: 1.5) { shell.exits.isEmpty }, "前提: 終わりをまだ読んでいない")
    resume.signal()

    shell.waitForExit()
    XCTAssertEqual(shell.text(), "last")
  }

  func testAProgramThatCannotStartLeavesTheReasonOnTheScreen() throws {
    let shell = try host(.program(["/no/such/shell"]))

    shell.waitForExit()

    XCTAssertEqual(shell.exits.map(\.status), [.code(1)])
    XCTAssertTrue(shell.text().hasPrefix("/no/such/shell: "), shell.text())
  }

  func testALaunchTheShellCannotReceiveIsRejected() throws {
    let nul = "\u{0}"
    var withoutArguments = ShellLaunch.sh("true")
    withoutArguments.arguments = []
    var withNulInEnvironment = ShellLaunch.sh("true")
    withNulInEnvironment.environment.append(Array("NAME=a\(nul)b".utf8))
    let launches = [
      "引数が空": withoutArguments,
      "引数の NUL": .sh("true \(nul)"),
      "環境変数の NUL": withNulInEnvironment,
      "作業フォルダーの NUL": .sh("true", in: "/usr\(nul)/bin"),
    ]
    for (name, launch) in launches {
      XCTAssertThrowsError(try host(launch), name)
    }
  }

  func testAnEndedTerminalIsReleasedWithItsHistory() throws {
    let shell = try host(.sh("echo ended"))
    shell.waitForExit()
    weak let terminal = shell.terminal

    shell.release()

    pumpMain(until: { terminal == nil }, "終わった端末が解放される")
  }

  func testALongInputReachesTheShellInOrderWhileItsOutputIsRead() throws {
    let received = TestScratch.caseDir.appendingPathComponent("received")
    let input = Array((1...50_000).map { "\($0)\n" }.joined().utf8)
    let shell = try host(
      .sh("stty raw -echo; echo ready; head -c \(input.count) | tee '\(received.path)'"))
    shell.waitForText("ready")

    for start in stride(from: 0, to: input.count, by: 70_001) {
      shell.terminal.write(Array(input[start..<min(start + 70_001, input.count)]))
    }

    shell.waitForExit()
    XCTAssertTrue(try Data(contentsOf: received) == Data(input), "渡した入力と、届いた入力が違う")
  }

  func testWaitingForAShellToEndDoesNotHoldUpOtherTerminals() throws {
    let gate = TestScratch.caseDir.appendingPathComponent("gate")
    defer { try? Data().write(to: gate) }
    let isWaiting = "[ ! -e '\(gate.path)' ] && [ -d '\(TestScratch.caseDir.path)' ]"
    let stubborn = try host(
      .sh("trap '' HUP; echo ready; while \(isWaiting); do sleep 0.05; done; echo ended"))
    let other = try host(.sh("echo ready; read line; echo got-$line; read line"))
    stubborn.waitForText("ready")
    other.waitForText("ready")

    stubborn.terminal.stop()
    other.type("input\n")
    other.waitForText("got-input")
    XCTAssertEqual(stubborn.exits, [], "SIGHUP を無視するシェルは、自分で終わるまで待つ")
    try Data().write(to: gate)

    stubborn.waitForExit()
    XCTAssertEqual(stubborn.exits.map(\.status), [.code(0)])
    XCTAssertTrue(stubborn.text().contains("ended"), stubborn.text())
  }

  func testAProgramThatCatchesTheHangUpIsNotFloodedWithIt() throws {
    let count = """
      import signal, sys, time
      hangUps = 0
      def caught(*_):
        global hangUps
        hangUps += 1
      signal.signal(signal.SIGHUP, caught)
      print("ready", flush=True)
      while hangUps == 0: time.sleep(0.01)
      end = time.monotonic() + 1
      while time.monotonic() < end: time.sleep(0.01)
      print(f"caught {hangUps};", flush=True)
      """
    let shell = try host(.python(count))
    shell.waitForText("ready")

    shell.terminal.stop()

    shell.waitForExit()
    let text = shell.text()
    let caught = try XCTUnwrap(text.firstMatch(of: #/caught (\d+);/#).flatMap { Int($0.1) }, text)
    XCTAssertLessThan(caught, 20, "1 秒間に届いた SIGHUP")
  }

  func testOnlyAUsableOrClearedWorkingDirectoryIsReported() throws {
    let folders = [
      "file://localhost/tmp/a", "file://localhost/tmp/a%00b", "file://localhost/tmp/%1b%5b31m",
      "kitty-shell-cwd://localhost?relative", "",
    ].map { #"\033]7;\#($0)\007"# }
    let shell = try host(.sh("printf '%b' '\(folders.joined())'; echo ready; read line"))

    shell.waitForText("ready")

    XCTAssertEqual(shell.reported.folders, ["/tmp/a", ""])
  }

  func testAnOperationFromTheReplacedConnectionIsIgnored() throws {
    let shell = try host(.sh("read line; echo \"got $line;\"; read line"))
    let (replaced, current) = (SilentReceiver(), SilentReceiver())
    shell.terminal.attach(replaced)
    shell.terminal.attach(current)

    shell.terminal.write(Array("replaced".utf8), from: replaced)
    shell.terminal.stop(from: replaced)
    shell.terminal.write(Array("current\n".utf8), from: current)

    shell.waitForText("got current;")
  }

  func testPasswordInputIsReportedOnlyWhileTheTerminalIsVisible() throws {
    let shell = try host(
      .sh(
        """
        stty -echo; echo ready; read line
        for change in -icanon icanon echo; do stty $change; read line; done
        stty -echo; echo hidden; read line
        """))
    let twoChecks = 0.5
    shell.waitForText("ready")
    XCTAssertTrue(holds(for: twoChecks) { shell.reported.isEmpty }, "見えていると伝える前: \(shell.reported)")

    shell.terminal.setVisible(true)
    var expected: [HostedTerminal.Event] = [.passwordInput(true)]
    pumpMain(until: { shell.reported == expected }, "\(shell.reported)")
    for (change, isPassword) in [("-icanon", false), ("icanon", true), ("echo", false)] {
      shell.type("\n")
      expected.append(.passwordInput(isPassword))
      pumpMain(until: { shell.reported == expected }, "stty \(change): \(shell.reported)")
    }

    shell.terminal.setVisible(false)
    shell.type("\n")
    shell.waitForText("hidden")
    XCTAssertTrue(
      holds(for: twoChecks) { shell.reported == expected }, "見えなくなった後: \(shell.reported)")
  }

  func testAScreenIsDiscardedHoweverItsConnectionIsLostBeforeItIsShown() throws {
    let losses: [String: (HostedTerminal, SilentReceiver) -> Void] = [
      "接続が切れる": { terminal, lost in terminal.detach(lost) },
      "別の接続に引き継がれる": { terminal, _ in terminal.attach(SilentReceiver()) },
    ]
    for (name, lose) in losses {
      let shell = try host(.sh("echo unshown; read line"))
      shell.waitForText("unshown")
      let receiver = SilentReceiver()
      shell.terminal.attach(receiver)
      shell.terminal.sendScreen(as: .vt, size: nil, to: receiver)
      shell.waitForText("unshown")

      lose(shell.terminal, receiver)

      XCTAssertFalse(shell.text().contains("unshown"), "\(name): \(shell.text())")
    }
  }

  func testAConnectionThatHasShownAScreenKeepsTheOnesSentAgain() throws {
    let shell = try host(.sh("echo kept; read line"))
    shell.waitForText("kept")
    let (shown, next) = (SilentReceiver(), SilentReceiver())
    shell.terminal.attach(shown)
    shell.terminal.sendScreen(as: .vt, size: nil, to: shown)
    shell.terminal.screenShown(by: shown)
    shell.terminal.sendScreen(as: .vt, size: nil, to: shown)
    shell.terminal.detach(shown)
    XCTAssertTrue(shell.text().contains("kept"), "映し終えた接続に送り直した後: \(shell.text())")

    shell.terminal.attach(next)
    shell.terminal.screenShown(by: next)
    shell.terminal.sendScreen(as: .vt, size: nil, to: next)
    shell.terminal.sendScreen(as: .vt, size: nil, to: next)
    shell.terminal.detach(next)
    XCTAssertFalse(shell.text().contains("kept"), "次の接続が映し終える前に切れた後: \(shell.text())")
  }

  func testTheContentIsKeptWhenAnAdditionalScreenIsLostBeforeItIsShown() throws {
    let shell = try host(.sh("echo kept; read line"))
    shell.waitForText("kept")
    let additional = SilentReceiver()
    shell.terminal.attach(additional, as: .additional(name: "別の画面"))
    shell.terminal.takeControl(for: additional)
    shell.terminal.sendScreen(as: .vt, size: HostedShell.size, to: additional)

    shell.terminal.detach(additional)

    XCTAssertTrue(shell.text().contains("kept"), shell.text())
  }

  func testAScreenKeptDuringALongSequenceIsNotDiscardedWithTheNextConnection() throws {
    let written = TestScratch.caseDir.appendingPathComponent("written")
    let shell = try host(
      .sh(
        """
        stty -echo; echo FIRST; read line
        printf '\\033]2;'; head -c 1500000 /dev/zero | tr '\\0' a; touch '\(written.path)'
        read line; printf '\\007\\033]2;ended\\007'; read line
        """))
    shell.waitForText("FIRST")
    let lost = SilentReceiver()
    shell.terminal.attach(lost)
    shell.terminal.sendScreen(as: .vt, size: nil, to: lost)
    shell.type("\n")
    pumpMain(
      until: { FileManager.default.fileExists(atPath: written.path) }, timeout: 60,
      "1MiB を超える制御シーケンスの途中になる")
    shell.terminal.detach(lost)

    let next = SilentReceiver()
    shell.terminal.attach(next)
    shell.type("\n")
    pumpMain(until: { shell.reported.titles.contains("ended") }, "制御シーケンスが終わる")
    shell.terminal.detach(next)

    XCTAssertTrue(shell.text().contains("FIRST"), "画面を渡していない接続が切れた後: \(shell.text())")
  }

  func testTheListIsAnsweredWhileATerminalIsBusy() throws {
    let id = TerminalID(1)
    let shell = try host(.sh("printf '\\033]2;latest\\007'; read line"))
    pumpMain(until: { shell.reported.titles.contains("latest") }, "前提: タイトルが変わる")
    let resume = DispatchSemaphore(value: 0)
    let listed = LockedBox<RunningTerminal?>(nil)
    shell.terminal.readText(scrollback: true) { _ in resume.wait() }

    DispatchQueue.global().async { [terminal = shell.terminal!] in
      listed.set(terminal.running(as: id))
    }

    let isAnswered = sleepUntil(10) { listed.get() != nil }
    resume.signal()
    XCTAssertTrue(isAnswered, "端末のキューが空くのを待っている")
    XCTAssertEqual(listed.get()?.title, "latest")
    shell.terminal.stop()
    pumpMain(until: { shell.terminal.running(as: id) == nil }, "停止を頼まれた端末が、一覧から消える")
  }

  func testFilesOpenedByTheHostDoNotReachTheShell() throws {
    let file = TestScratch.caseDir.appendingPathComponent("opened")
    try Data().write(to: file)
    let opened = open(file.path, O_RDONLY)
    defer { close(opened) }
    XCTAssertEqual(fcntl(opened, F_GETFD) & FD_CLOEXEC, 0, "前提: 起動するプログラムに渡る開き方をしている")

    let shell = try host(
      .sh("if [ -e /dev/fd/\(opened) ]; then echo leaked; else echo closed; fi"))
    shell.waitForExit()

    XCTAssertEqual(
      shell.text().trimmingCharacters(in: .whitespacesAndNewlines), "closed")
  }

  func testAPipelineEndsWhenItsReaderIsGoneEvenIfTheHostIgnoresSIGPIPE() throws {
    let previous = signal(SIGPIPE, SIG_IGN)
    defer { signal(SIGPIPE, previous) }

    let shell = try host(.sh("yes | head -n 1; echo ${PIPESTATUS[0]}"))
    shell.waitForExit()

    XCTAssertEqual(shell.text(), "y\n\(128 + SIGPIPE)")
  }
}
