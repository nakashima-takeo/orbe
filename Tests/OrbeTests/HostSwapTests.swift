import Foundation
import OrbeTerminalCore
import OrbeTerminalWire
import OrbeTestSupport
import XCTest

@testable import OrbeTerminalHost

final class HostSwapTests: OrbeTestCase {
  static let swapAttempts = 3
  private static let swapKind: UInt8 = 14
  private static let laterKind: UInt8 = 99
  private static let backgroundPriority: Int32 = 4
  static let counted = TerminalID(1)
  static let other = TerminalID(2)
  private static let count = """
    import os, sys, time
    print("\\x1b]2;counting\\x07\\x1b]7;file://localhost/usr/bin\\x07", end="")
    count = 0
    while not os.path.exists(sys.argv[1]):
      print(f"n{count};", flush=True)
      count += 1
      time.sleep(0.005)
    print(f"total {count};", flush=True)
    sys.exit(7)
    """
  private static let saveInput = """
    import os, sys, time, tty
    tty.setraw(0)
    print("ready", flush=True)
    while not os.path.exists(sys.argv[1]): time.sleep(0.01)
    typed = b""
    while len(typed) < int(sys.argv[3]): typed += os.read(0, 65536)
    open(sys.argv[2], "wb").write(typed)
    """

  func testShellsKeepTheirScreensAndInputAcrossSwaps() throws {
    let current = ControlProcess.executable("orbe-terminal-host")
    let later = try laterVersion(of: current)
    let host = try startHost()
    let requester = try requester()
    let input = Array((0..<50_000).map { "\($0)\n" }.joined().utf8)
    let saved = scratch("input")
    let kept = Data("kept".utf8)
    let shells = [
      try show(Self.counted, launching: .python(Self.count, gate.path)),
      try show(
        Self.other,
        launching: .python(Self.saveInput, gate.path, saved.path, "\(input.count)")),
    ]
    let launched = SuspendingClock.now
    shells[0].waitForText("n0;")
    shells[1].waitForText("ready")
    shells[0].send(.keep(kept))
    shells[1].send(.input(input))
    shells.forEach { $0.send(Frame(kind: Self.laterKind, payload: [])) }
    pumpMain(
      until: { shells.allSatisfy { !$0.unsupportedKinds.isEmpty } }, timeout: HostProcess.timeout,
      "預ける値と入力が端末ホストに届く")
    let report = Data(#"{"terminal":\#(Self.other.rawValue),"state":"waiting"}"#.utf8)
    try HostReporter.send(report, to: scratch("report.sock").path)
    shells.forEach { $0.close() }

    for version in [later, current] {
      let hash = try codeHash(of: version)
      XCTAssertNotEqual(requester.version, hash)
      for _ in 0..<Self.swapAttempts where requester.version != hash {
        try requestSwap(to: version, from: requester)
      }
      XCTAssertEqual(requester.version, hash, "\(requester.swapAnswers)")
    }
    XCTAssertTrue(host.isRunning)
    let lock = Darwin.open(scratch("terminal-host.lock").path, O_RDWR | O_CLOEXEC)
    defer { close(lock) }
    let isLocked = flock(lock, LOCK_EX | LOCK_NB) == -1 && errno == EWOULDBLOCK
    XCTAssertTrue(isLocked, "入れ替わった端末ホストが、ロックを手放した")
    XCTAssertEqual(requester.runningTerminals().map(\.kept), [kept, nil], "画面側から預かった値")
    try show(TerminalID(3), launching: .sh("echo \"limit $(ulimit -n);\"; read line"))
      .waitForText("limit \(HostProcess.openFileLimit);")

    let shown = try [Self.counted, Self.other].map { try show($0) }
    XCTAssertEqual(shown[0].state?.title, "counting")
    XCTAssertEqual(
      shown.map { $0.state?.workingDirectory }, ["/usr/bin", ""], "プログラムが知らせたフォルダーだけを伝える")
    shown[1].send(.reportsApplied)
    try HostReporter.send(report, to: scratch("report.sock").path)
    pumpMain(until: { shown[1].reports.count > 1 }, timeout: HostProcess.timeout, "報告が届く")
    XCTAssertEqual(shown[1].reports, [[.hook(report)], [.hook(report)]], "入れ替わる前の報告と、後の報告")
    let elapsed = launched.duration(to: .now)
    try openGate()
    pumpMain(
      until: { shown.allSatisfy { !$0.exits.isEmpty } }, timeout: HostProcess.timeout,
      "引き継いだシェルの終了が届く")
    try expectEveryLineOnce(on: shown[0])
    let exit = try XCTUnwrap(shown[0].exits.first)
    XCTAssertEqual(exit.status, .code(7))
    XCTAssertGreaterThan(exit.runtime, elapsed, "入れ替わる前からの実行時間")
    let received = try Data(contentsOf: saved)
    XCTAssertTrue(received == Data(input), "届いた入力: \(received.count) / \(input.count) バイト")
  }

  func testAVersionThatCannotTakeOverIsRefusedAndTheTerminalsContinue() throws {
    _ = try startHost()
    let requester = try requester()
    let commit = try XCTUnwrap(requester.ghosttyCommit)
    let shells = [
      try show(Self.counted, launching: .python(Self.count, gate.path)),
      try show(Self.other, launching: .echo),
    ]
    shells[0].waitForText("n0;")
    shells.forEach { $0.close() }
    let faults = [
      HostSwapFault("起動の直後に終わる", commit, "launch", tried: []),
      HostSwapFault("名乗った後に終わる", commit, "greeted", tried: []),
      HostSwapFault(
        "引き継ぎを読めない", commit, "handover", tried: [["1": "snapshot", "2": "snapshot"]]),
      HostSwapFault(
        "1 つの端末を読めない", commit, "terminal",
        tried: [
          ["1": "snapshot", "2": "snapshot"], ["1": "vt", "2": "snapshot"],
          ["1": "none", "2": "snapshot"],
        ]),
      HostSwapFault(
        "読むたびに大量に書き、1 つの端末を読めない", commit, "verbose",
        tried: [
          ["1": "snapshot", "2": "snapshot"], ["1": "vt", "2": "snapshot"],
          ["1": "none", "2": "snapshot"],
        ]),
      HostSwapFault(
        "上限を超えて書き、1 つの端末を読めない", commit, "excessive",
        tried: [["1": "snapshot", "2": "snapshot"]]),
      HostSwapFault(
        "引き継ぎに無い端末を読めない", commit, "unknown", tried: [["1": "snapshot", "2": "snapshot"]]),
      HostSwapFault(
        "書き込み側を受け継いだ孫を残して終わる", commit, "orphan",
        tried: [["1": "snapshot", "2": "snapshot"]]),
      HostSwapFault("署名を読めないのに起動された", commit, "silent", isSigned: false, tried: []),
      HostSwapFault("中身を表す値を名乗らない", commit, "unnamed", tried: []),
      HostSwapFault(
        "ghostty のコミットが違い、引き継ぎを読めない", "other", "handover", tried: [["1": "vt", "2": "vt"]]),
    ]

    for (index, fault) in faults.enumerated() {
      try expectRefusal(of: fault, writtenTo: "version-\(index)", from: requester)
    }

    let staying = try show(Self.other)
    let version = try XCTUnwrap(faults.last).write(to: scratch("version-staying"))
    XCTAssertEqual(try requestSwap(to: version, from: requester), "other connections remain")
    XCTAssertEqual(try HostSwapFault.tried(by: version), [], "ほかの接続が残っている")
    staying.send(.swapHost(executable: version.path))
    staying.type("typed\n")
    staying.waitForText("got typed")
    XCTAssertEqual(staying.unsupportedKinds, [Self.swapKind], "端末に結び付いた接続からの要求")
    let shown = try show(Self.counted)
    let report = Data(#"{"terminal":\#(Self.counted.rawValue),"state":"waiting"}"#.utf8)
    try HostReporter.send(report, to: scratch("report.sock").path)
    pumpMain(
      until: { shown.reports == [[.hook(report)]] }, timeout: HostProcess.timeout, "断った後の報告が届く")
    try openGate()
    pumpMain(until: { !shown.exits.isEmpty }, timeout: HostProcess.timeout, "シェルの終了が届く")
    try expectEveryLineOnce(on: shown)
  }

  func testAVersionReplacedWhileItIsBeingTriedIsRefused() throws {
    let current = ControlProcess.executable("orbe-terminal-host")
    _ = try startHost()
    let requester = try requester()
    let commit = try XCTUnwrap(requester.ghosttyCommit)
    try show(Self.other, launching: .echo).close()
    let faults = [
      HostSwapFault("起動した直後に置き換わる", commit, "replaced", tried: []),
      HostSwapFault("名乗る直前に置き換わる", commit, "replacedBeforeGreeting", tried: []),
      HostSwapFault(
        "引き継ぎを読み終えたときに置き換わる", commit, "replacedAfterReading",
        tried: [["2": "snapshot"]]),
    ]

    for (index, fault) in faults.enumerated() {
      let later = try HostSwapFault("置き換えた版", commit, "handover", tried: [])
        .write(to: scratch("later"))
      let identity = try XCTUnwrap(ExecutableIdentity.of(later))
      let version = try fault.write(to: scratch("version-\(index)"))

      let refusal = try requestSwap(to: version, from: requester)

      XCTAssertNotNil(refusal, fault.name)
      XCTAssertEqual(
        try HostSwapFault.tried(by: version), fault.tried, "\(fault.name): \(refusal ?? "")")
      XCTAssertEqual(ExecutableIdentity.of(version), identity, "前提: \(fault.name)")
      XCTAssertEqual(requester.version, try codeHash(of: current), fault.name)
    }
  }

  func testTheTrialEndsAsSoonAsTheScreenThatAskedForItIsGone() throws {
    let alreadySwapping = "already swapping"
    _ = try startHost()
    let (requester, other) = (try requester(), try requester())
    let commit = try XCTUnwrap(requester.ghosttyCommit)
    let version = try HostSwapFault("名乗らない", commit, "silent", tried: [])
      .write(to: scratch("version"))
    requester.send(.swapHost(executable: version.path))
    pumpMain(
      until: { (try? HostSwapFault.tried(by: version).isEmpty) == false },
      timeout: HostProcess.timeout, "試しの起動が始まる")
    let trial = try XCTUnwrap(
      HostSwapFault.tried(by: version).first?["プロセス番号"].flatMap { pid_t($0) })
    XCTAssertEqual(try requestSwap(to: version, from: other), alreadySwapping)

    requester.close()

    pumpMain(until: { kill(trial, 0) != 0 }, timeout: 5, "名乗りの期限を待たずに、試しの起動が終わる")
    // 試しの起動の一時フォルダーは、次の入れ替えを受け付ける前に消える。先に端末ホストを止めると、残る。
    pumpMain(
      until: { (try? requestSwap(to: scratch("missing"), from: other)) != alreadySwapping },
      timeout: HostProcess.timeout, "次の入れ替えを受け付ける")
  }

  func testTheHostHasNoThreadThatABusyMacWouldLeaveUnscheduledAndStallTheSwap() throws {
    let host = try startHost()
    let requester = try requester()
    try show(Self.other, launching: .echo).close()
    let commit = try XCTUnwrap(requester.ghosttyCommit)
    let version = try HostSwapFault("引き継ぎを読めない", commit, "handover", tried: [])
      .write(to: scratch("version"))

    XCTAssertNotNil(try requestSwap(to: version, from: requester))
    let priorities = host.threadPriorities
    XCTAssertGreaterThan(
      try XCTUnwrap(priorities.min()), Self.backgroundPriority, "スレッドの優先度: \(priorities)")
  }

  private var socket: URL { scratch("host.sock") }
  var gate: URL { scratch("gate") }

  func scratch(_ name: String) -> URL { TestScratch.caseDir.appendingPathComponent(name) }

  func openGate() throws { try Data().write(to: gate) }

  func startHost() throws -> HostProcess {
    try startHostProcess(["--state-dir", TestScratch.caseDir.path])
  }

  func requester() throws -> HostPeer {
    let peer = try HostPeer.reaching(socket)
    pumpMain(until: { !peer.swapAnswers.isEmpty }, timeout: HostProcess.timeout, "名乗りが届く")
    return peer
  }

  func show(_ id: TerminalID, launching launch: ShellLaunch? = nil) throws -> HostPeer {
    let peer = try HostPeer.reaching(socket)
    peer.send(launch.map { .launch($0, as: id) } ?? .open(id))
    peer.send(.requestScreen(size: HostedShell.size, encoding: .vt))
    pumpMain(
      until: { peer.messages.contains(.screenEnd) }, timeout: HostProcess.timeout,
      "端末 \(id.rawValue) の画面が届く")
    peer.send(.screenShown)
    return peer
  }

  private func expectRefusal(
    of fault: HostSwapFault, writtenTo name: String, from peer: HostPeer
  ) throws {
    let timedOut = HostSwap.Failure.readingTimedOut.reason
    var refusal: String?
    var tried: [[String: String]] = []
    // 混んだ Mac では、読み取りの途中で期限が来ることがある。その回からは、版の扱いが分からないので、頼み直す。
    for attempt in 0..<Self.swapAttempts where attempt == 0 || refusal == timedOut {
      let version = try fault.write(to: scratch("\(name)-\(attempt)"))
      refusal = try requestSwap(to: version, from: peer)
      tried = try HostSwapFault.tried(by: version)
    }
    XCTAssertNotNil(refusal, fault.name)
    XCTAssertNotEqual(refusal, timedOut, fault.name)
    XCTAssertEqual(tried, fault.tried, "\(fault.name): \(refusal ?? "")")
  }

  // 断られた理由を返す。
  @discardableResult
  func requestSwap(
    to executable: URL, from peer: HostPeer, whileReading body: (() throws -> Void)? = nil
  ) throws -> String? {
    let count = peer.swapAnswers.count
    peer.send(.swapHost(executable: executable.path))
    if let body {
      pumpMain(
        until: {
          peer.swapAnswers.count > count
            || (try? HostSwapFault.tried(by: executable).isEmpty) == false
        }, timeout: HostProcess.timeout, "引き継ぎを読み始める")
      try body()
      try openGate()
    }
    pumpMain(
      until: { peer.swapAnswers.count > count }, timeout: HostProcess.timeout, "入れ替えの答えが届く")
    guard case .swapRefused(let reason) = peer.swapAnswers.last, !reason.isEmpty else { return nil }
    return reason
  }

  private func expectEveryLineOnce(
    on peer: HostPeer, file: StaticString = #filePath, line: UInt = #line
  ) throws {
    let screen = try TerminalScreen(
      size: HostedShell.size,
      launchSettings: TerminalLaunchSettings(
        scrollbackByteLimit: nil, scrollbackLineLimit: nil, graphemeWidth: .unicode),
      settings: .fallback, workingDirectory: nil)
    peer.messages.output.withUnsafeBytes(screen.process)
    let text = screen.text(scrollback: true)
    let lines = text.matches(of: #/n(\d+);/#).compactMap { Int($0.1) }
    let total = text.firstMatch(of: #/total (\d+);/#).flatMap { Int($0.1) }
    XCTAssertEqual(total, lines.count, file: file, line: line)
    XCTAssertTrue(lines == Array(lines.indices), "欠けたか重複した行がある", file: file, line: line)
  }

  private func laterVersion(of executable: URL) throws -> URL {
    let later = scratch("later")
    try FileManager.default.copyItem(at: executable, to: later)
    let signing = codesign(["--force", "--sign", "-", "--identifier", "later", later.path])
    XCTAssertEqual(signing.status, 0, signing.stderr)
    return later
  }

  private func codeHash(of executable: URL) throws -> String {
    let description = codesign(["--display", "--verbose=3", executable.path]).stderr
    return String(try XCTUnwrap(description.firstMatch(of: #/CDHash=([0-9a-f]+)/#), description).1)
  }

  private func codesign(_ arguments: [String]) -> ControlProcess.Outcome {
    ControlProcess.run(
      URL(fileURLWithPath: "/usr/bin/codesign"), arguments, env: ControlProcess.childEnv())
  }
}

extension HostSwapTests {
  func testATerminalThatStopsAfterTheDeadlineKeepsRunning() throws {
    let exited = expectation(description: "シェルの終了が届く")
    let terminal = try HostedTerminal.start(
      .sh("read line"), size: TerminalSize(columns: 80, rows: 24, cellWidth: 8, cellHeight: 16),
      launchSettings: .fallback, settings: .fallback
    ) { event in
      if case .exited = event { exited.fulfill() }
    }
    let resume = DispatchSemaphore(value: 0)
    terminal.readText(scrollback: false) { _ in resume.wait() }

    XCTAssertNil(terminal.suspend(until: .now() + .milliseconds(50)))
    resume.signal()
    terminal.write(Array("\n".utf8))

    wait(for: [exited], timeout: HostProcess.timeout)
  }

  func testATerminalThatCannotBeHandedOverInTimeCancelsTheSwapAndEveryTerminalContinues() throws {
    _ = try startHost()
    let requester = try requester()
    let commit = try XCTUnwrap(requester.ghosttyCommit)
    let written = scratch("written")
    let counting = try show(Self.counted, launching: .python(Self.count, gate.path))
    let unfinished = try show(
      Self.other,
      launching: .sh(
        """
        stty -echo; read line; printf '\\033]2;'; head -c 1500000 /dev/zero | tr '\\0' a
        touch '\(written.path)'; read line; printf '\\007got %s;' "$line"; read line
        """))
    counting.waitForText("n0;")
    unfinished.type("\n")
    pumpMain(
      until: { FileManager.default.fileExists(atPath: written.path) },
      timeout: HostProcess.timeout, "長い制御シーケンスの途中まで書く")
    [counting, unfinished].forEach { $0.close() }
    let version = try HostSwapFault("引き継ぎを読めない", commit, "handover", tried: [])
      .write(to: scratch("version"))

    var refusal: String?
    // 混んだ Mac では、端末を止め始めるより前の期限で断られることがある。
    for _ in 0..<Self.swapAttempts where refusal?.hasPrefix("a terminal ") != true {
      refusal = try requestSwap(to: version, from: requester)
    }
    XCTAssertTrue(refusal?.hasPrefix("a terminal ") == true, "断られた理由: \(refusal ?? "")")
    XCTAssertEqual(try HostSwapFault.tried(by: version), [])

    let continued = try HostPeer.reaching(socket)
    continued.send(.open(Self.other))
    continued.type("typed\n")
    continued.send(.requestScreen(size: HostedShell.size, encoding: .vt))
    continued.waitForText("got typed;")
    let shown = try show(Self.counted)
    try openGate()
    pumpMain(until: { !shown.exits.isEmpty }, timeout: HostProcess.timeout, "シェルの終了が届く")
    try expectEveryLineOnce(on: shown)
  }
}
