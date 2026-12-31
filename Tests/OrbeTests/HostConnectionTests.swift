import OrbeTerminalCore
import OrbeTerminalHost
import OrbeTerminalWire
import OrbeTestSupport
import XCTest

@testable import Orbe

final class HostConnectionTests: OrbeTestCase {
  private static let launchKind: UInt8 = 1
  private static let openKind: UInt8 = 2
  private static let resizeKind: UInt8 = 5
  private static let keepKind: UInt8 = 16
  private static let laterKind: UInt8 = 99
  private static let newSize = TerminalSize(columns: 100, rows: 30, cellWidth: 8, cellHeight: 16)

  override func setUpWithError() throws {
    try super.setUpWithError()
    _ = Ghostty.shared
  }

  func testOnlyTheUserOfTheHostIsAccepted() throws {
    let host = try startTerminalHost(allowedUser: geteuid() + 1)

    let peer = try host.peer()

    pumpMain(until: { peer.isClosed }, "届いたもの: \(peer.messages)")
    XCTAssertEqual(peer.messages, [])
    for socket in [host.socketPath, host.reportSocket] {
      let attributes = try FileManager.default.attributesOfItem(atPath: socket)
      XCTAssertEqual(attributes[.posixPermissions] as? Int, 0o600, socket)
    }
  }

  func testAHostOfAnotherUserIsNotConnectedTo() {
    let socketOfSystemUser = "/var/run/mDNSResponder"

    XCTAssertThrowsError(try UnixSocket.connect(to: socketOfSystemUser)) { error in
      XCTAssertEqual((error as? POSIXError)?.code, .EPERM)
    }
  }

  func testARequestTheHostCannotReadIsAnsweredAndTheConnectionContinues() throws {
    let host = try startTerminalHost()
    let id = host.newID()
    let peer = try host.peer()
    let later = Self.laterKind

    peer.send(Frame(kind: later, payload: [1]))
    peer.send(Frame(kind: Self.launchKind, payload: Array("{}".utf8)))
    peer.send(
      .launch(
        .sh("stty -echo; echo ready; while read line; do echo \"$line $(stty size)\"; done"), as: id
      ))
    peer.send(.open(id))
    peer.send(Frame(kind: Self.resizeKind, payload: Array("{}".utf8)))
    peer.send(.requestScreen(size: HostedShell.size, encoding: .vt))
    peer.send(.resize(Self.newSize))
    pumpMain(until: { peer.text.contains("ready") }, "画面: \(peer.text)")
    peer.type("typed\n")
    pumpMain(until: { peer.text.contains("typed 30 100") }, "画面: \(peer.text)")

    let unread = [later, Self.launchKind, Self.openKind, Self.resizeKind]
    XCTAssertEqual(peer.unsupportedKinds, unread)

    let longest = [UInt8](repeating: 0, count: Frame.payloadLimit)
    peer.send(Frame(kind: later, payload: longest))
    pumpMain(until: { peer.unsupportedKinds == unread + [later] }, "上限ちょうどの中身への応答")
    peer.send(Frame(kind: later, payload: longest + [0]))
    pumpMain(until: { peer.isClosed }, "上限を超えた中身で閉じる")
  }

  func testATerminalIsReachedByItsNumberFromOneConnectionAtATime() throws {
    let host = try startTerminalHost()
    let (id, unused) = (host.newID(), host.newID())
    let echo = ShellLaunch.sh(
      "stty -echo; while read line; do echo \"got $line $(stty size)\"; done")
    let first = try host.peer()
    first.send(.launch(echo, as: id))
    pumpMain(until: { first.isAttached }, "起動する")

    let second = try host.peer()
    second.send(.launch(echo, as: id))
    second.send(.launch(.program([]), as: unused))
    second.send(.open(unused))
    second.send(.open(id))
    second.send(.requestScreen(size: Self.newSize, encoding: .vt))
    second.type("typed\n")

    pumpMain(until: { second.text.contains("got typed 30 100") }, "画面: \(second.text)")
    XCTAssertEqual(
      second.refusals, [.idInUse, .launchFailed(errno: EINVAL), .terminalNotFound])
    pumpMain(until: { first.isClosed }, "引き継がれた接続が閉じる")
    XCTAssertEqual(first.exits, [])
  }

  func testAValueGivenBeforeTheLaunchStaysWithTheShellWhenTheScreenIsLostBeforeTheReply() throws {
    let host = try startTerminalHost()
    let relay = try relay(to: host, commit: nil)
    let screen = connectedScreen(relay.screenEnd)
    let value = Data("value".utf8)
    relay.hold()
    screen.connection.keep(value)
    try screen.launch(.sh("exec cat"), as: host.newID())
    pumpMain(until: { relay.requests.contains(.keep(value)) }, "起動の応答を待たずに、値を送る")
    XCTAssertEqual(screen.events, [], "前提: 起動の応答が届いていない")

    relay.close()

    var terminals: [RunningTerminal] = []
    let isKept = try waitUntil {
      terminals = try host.peer().runningTerminals()
      return terminals.map(\.kept) == [value]
    }
    XCTAssertTrue(isKept, "動いている端末: \(terminals)")
  }

  func testALongLaunchInputReachesTheShellWithTheValueGivenBeforeTheLaunch() throws {
    let host = try startTerminalHost()
    let screen = connectedScreen(try host.connect())
    let received = TestScratch.caseDir.appendingPathComponent("received")
    let input = (0..<200_000).map { "\($0)\n" }.joined()
    XCTAssertGreaterThan(ScreenMessage.input(Array(input.utf8)).frames.count, 1, "前提: 分けて送る長さ")
    var launch = ShellLaunch.sh(
      "stty -echo; head -c \(input.utf8.count) > '\(received.path)'; exec cat")
    launch.input = Array(input.utf8)
    screen.connection.keep(Data("value".utf8))

    try screen.launch(launch, as: host.newID())

    pumpMain(
      until: { (try? Data(contentsOf: received))?.count == input.utf8.count }, timeout: 60,
      "すべての入力が、シェルに届く")
    XCTAssertTrue(try Data(contentsOf: received) == Data(input.utf8), "届いた入力が、送ったものと違う")
    XCTAssertEqual(try host.peer().runningTerminals().map(\.kept), [Data("value".utf8)])
  }

  func testALaunchIsNotRepeatedOnceItsReplyHasArrived() throws {
    let host = try startTerminalHost()
    let received = TestScratch.caseDir.appendingPathComponent("received")
    let screen = connectedScreen(try host.connect())
    try screen.launch(
      .sh("read line; touch '\(received.path)'; read line"), as: host.newID())
    screen.type("\n")
    XCTAssertTrue(
      sleepUntil(10) { FileManager.default.fileExists(atPath: received.path) },
      "前提: 起動の応答の後に送る入力が、シェルに届く")
    XCTAssertEqual(screen.events, [], "前提: 起動の応答が main に届いていない")

    XCTAssertFalse(screen.connection.abandonLaunch())
  }

  func testTheHostListsTheLatestValueWithinTheLimit() throws {
    let host = try startTerminalHost()
    let id = host.newID()
    let peer = try host.peer()
    let longest = Data(count: ScreenMessage.keptLimit)
    let screen = connectedScreen(try host.connect())
    try screen.launch(.sh("read line"), as: id)
    pumpMain(until: { !screen.events.isEmpty }, "起動する")
    func expectKept(_ value: Data, _ name: String) {
      XCTAssertTrue(
        waitUntil { peer.runningTerminals().map(\.kept) == [value] }, "\(name)が、一覧に載らない")
    }

    screen.connection.keep(Data("running".utf8))
    expectKept(Data("running".utf8), "起動した後の値")

    let reopened = connectedScreen(try host.connect())
    reopened.connection.keep(longest)
    reopened.open(id)
    expectKept(longest, "開き直すときに持っていた、上限ちょうどの値")

    let writer = try host.peer()
    writer.send(.open(id))
    writer.send(Frame(kind: Self.keepKind, payload: [UInt8](longest) + [0]))
    pumpMain(until: { writer.unsupportedKinds == [Self.keepKind] }, "上限を超えた値への応答")
    expectKept(longest, "上限を超えた値を断る前の値")
  }

  func testAnEndingHostRefusesLaunchesAndDoesNotReportItsShellsAsEnded() throws {
    let host = try startTerminalHost()
    let id = host.newID()
    let (peer, late) = (try host.peer(), try host.peer())
    peer.send(.launch(.sh("read line"), as: id))
    pumpMain(until: { peer.isAttached && !late.messages.isEmpty }, "起動する")

    peer.send(.stopHost)
    waitUntilHandled(by: peer)
    late.send(.launch(.sh("read line"), as: host.newID()))
    pumpMain(until: { !late.refusals.isEmpty }, "終わる途中の起動を断る")
    XCTAssertEqual(late.refusals, [.launchFailed(errno: ECANCELED)])
    peer.type("\n")

    pumpMain(until: { !host.hasTerminal(id) }, "シェルが終わる")
    waitUntilHandled(by: peer)
    XCTAssertEqual(peer.exits, [])
  }

  func testTheShellStartsOnceAllOfTheLaunchInputHasArrived() throws {
    let host = try startTerminalHost()
    let id = host.newID()
    let file = TestScratch.caseDir.appendingPathComponent("received")
    let parts = ["first\n", "last\n"]
    let statusReply = "\u{1b}[0n"
    let expected = parts.joined() + statusReply
    let launch = ScreenMessage.launch(
      .sh(
        """
        stty raw -echo; printf '\\033[5n'
        dd bs=1 count=\(expected.utf8.count) of='\(file.path)' 2>/dev/null
        """), as: id, inputLength: parts.joined().utf8.count)

    let interrupted = try host.peer()
    let peer = try host.peer()
    for peer in [interrupted, peer] {
      peer.send(launch)
      peer.type(parts[0])
      peer.send(.open(id))
      pumpMain(until: { !peer.unsupportedKinds.isEmpty }, "入力を待つ間の要求への応答")
      XCTAssertFalse(peer.isAttached, "入力がそろう前に起動した")
    }
    interrupted.close()
    pumpMain(until: { interrupted.isClosed }, "途中で切れる")
    XCTAssertFalse(try host.isRunning(id), "途中で切れた起動の端末")
    peer.type(parts[1])
    pumpMain(until: { !peer.exits.isEmpty }, "シェルの終了が届く")

    XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), expected)
  }

  func testTheEndIsSentOnceAfterTheLastScreen() throws {
    let host = try startTerminalHost()
    let shown = try host.peer()
    shown.send(
      .launch(.sh("stty -echo; read line; seq 1 5000; echo LAST; exit 7"), as: host.newID()))
    shown.send(.requestScreen(size: HostedShell.size, encoding: .vt))
    pumpMain(until: { shown.messages.contains(.screenEnd) }, "画面が届く")
    shown.type("\n")
    pumpMain(until: { shown.isClosed }, "送り終えた接続が閉じる")

    XCTAssertEqual(shown.exits.map(\.status), [.code(7)])
    XCTAssertEqual(shown.messages.last, shown.exits.first.map(HostMessage.exited))
    XCTAssertTrue(shown.text.hasSuffix("5000\r\nLAST\r\n"), "\(shown.text.suffix(100))")

    let unshown = try host.peer()
    unshown.send(.launch(.sh("echo LAST; exit 7"), as: host.newID()))
    pumpMain(until: { !unshown.exits.isEmpty }, "画面を求めなくても、終了が届く")
    XCTAssertEqual(unshown.messages.output, [], "画面を求める前の出力")
    unshown.send(.requestScreen(size: HostedShell.size, encoding: .vt))
    pumpMain(until: { unshown.isClosed }, "最後の画面を送った接続が閉じる")

    XCTAssertEqual(unshown.exits.map(\.status), [.code(7)])
    XCTAssertEqual(unshown.messages.last, .screenEnd)
    XCTAssertTrue(unshown.text.contains("LAST"), unshown.text)
  }

  func testAScreenRequestedDuringALongSequenceArrivesOnceTheSequenceOrTheShellEnds() throws {
    let host = try startTerminalHost()
    let endings = ["制御シーケンスが終わる": "printf '\\007LAST'; read line", "シェルが終わる": "exit 7"]
    for (name, ending) in endings {
      let id = host.newID()
      let written = TestScratch.caseDir.appendingPathComponent("written-\(id.rawValue)")
      let peer = try host.peer()
      peer.send(
        .launch(
          .sh(
            """
            stty -echo; echo FIRST; printf '\\033]2;'; head -c 1500000 /dev/zero | tr '\\0' a
            touch '\(written.path)'; read line; \(ending)
            """), as: id))
      pumpMain(until: { FileManager.default.fileExists(atPath: written.path) }, timeout: 60, name)

      peer.send(.requestScreen(size: HostedShell.size, encoding: .vt))
      peer.type("\n")

      pumpMain(until: { peer.messages.contains(.screenEnd) }, "\(name): 画面が届く")
      XCTAssertTrue(peer.text.contains("FIRST"), "\(name): \(peer.text.prefix(200))")
    }
  }

  func testAScreenThatFallsBehindGetsTheLatestScreenWithoutHoldingUpTheShell() throws {
    let host = try startTerminalHost()
    let started = TestScratch.caseDir.appendingPathComponent("started")
    let imageCounts = [5, 20]
    let shown = imageCounts.map { TestScratch.caseDir.appendingPathComponent("shown-\($0)") }
    let image = TestScratch.caseDir.appendingPathComponent("image")
    let side = 1000
    let imageSize = side * side * 3
    try Data(count: imageSize).write(to: image)
    let path = Data(image.path.utf8).base64EncodedString()
    let showImage = "\\033_Ga=t,q=2,f=24,s=\(side),v=\(side),i=1,t=f;\(path)\\033\\\\"
    let id = host.newID()
    let reports = try ["working", "waiting"].map { try report($0, to: id) }
    let peer = try host.peer()
    peer.send(
      .launch(
        .sh(
          """
          skip() { dd bs=1 count=$1 of=/dev/null 2>/dev/null; }
          show() {
            skip 1; for i in $(seq $1); do printf '\(showImage)'; done
            printf "shown $1\\033[5n"; skip 4; touch "$2"
          }
          echo $$ > '\(started.path)'
          stty raw -echo; echo ready
          show \(imageCounts[0]) '\(shown[0].path)'; show \(imageCounts[1]) '\(shown[1].path)'
          dd bs=1 count=5 2>/dev/null; exit 7
          """), as: id))
    peer.send(.requestScreen(size: HostedShell.size, encoding: .vt))
    pumpMain(until: { peer.text.contains("ready") }, "画面: \(peer.text)")
    let written = try String(contentsOf: started, encoding: .utf8)
    let shell = try XCTUnwrap(pid_t(written.trimmingCharacters(in: .whitespacesAndNewlines)))

    peer.stopReading()
    for (shown, report) in zip(shown, reports) {
      peer.type("\n")
      pumpMain(
        until: { FileManager.default.fileExists(atPath: shown.path) }, timeout: 60, "シェルが先へ進む")
      try HostReporter.send(report, to: host.reportSocket)
    }
    peer.type("typed")
    pumpMain(until: { kill(shell, 0) != 0 }, "受け取りを止めている間に、シェルが終わる")
    peer.startReading()
    pumpMain(until: { peer.isClosed }, timeout: 60, "遅れた分を受け取り終える")

    let messages = peer.messages
    XCTAssertEqual(messages.last, peer.exits.first.map(HostMessage.exited))
    XCTAssertEqual(peer.exits.map(\.status), [.code(7)])
    XCTAssertLessThan(
      messages.output.count, imageCounts.reduce(0, +) * imageSize, "捨てずに送った")
    XCTAssertEqual(peer.reports, reports.map { [.hook($0)] }, "画面の出力を捨てる前と後の報告")
    let latest = try XCTUnwrap(messages.lastIndex { if case .state = $0 { true } else { false } })
    let screen = messages[latest...]
    XCTAssertTrue(screen.contains(.screenEnd), "送り直した画面の終わりの印")
    let text = try XCTUnwrap(String(bytes: Array(screen).output, encoding: .utf8))
    for expected in ["shown \(imageCounts[1])", "typed"] {
      XCTAssertTrue(text.contains(expected), "送り直した画面の \(expected): \(text.suffix(200))")
    }
  }
}
