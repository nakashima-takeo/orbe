import Foundation
import OrbeTerminalCore
import OrbeTerminalWire
import OrbeTestSupport
import XCTest

@testable import OrbeTerminalHost

final class HostSwapTests: OrbeTestCase {
  private static let swapAttempts = 3
  private static let swapKind: UInt8 = 14
  private static let laterKind: UInt8 = 99
  private static let backgroundPriority: Int32 = 4
  private static let counted = TerminalID(1)
  private static let other = TerminalID(2)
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
      Fault("起動の直後に終わる", commit, "launch", tried: []),
      Fault("名乗った後に終わる", commit, "greeted", tried: []),
      Fault(
        "引き継ぎを読めない", commit, "handover", tried: [["1": "snapshot", "2": "snapshot"]]),
      Fault(
        "1 つの端末を読めない", commit, "terminal",
        tried: [
          ["1": "snapshot", "2": "snapshot"], ["1": "vt", "2": "snapshot"],
          ["1": "none", "2": "snapshot"],
        ]),
      Fault(
        "読むたびに大量に書き、1 つの端末を読めない", commit, "verbose",
        tried: [
          ["1": "snapshot", "2": "snapshot"], ["1": "vt", "2": "snapshot"],
          ["1": "none", "2": "snapshot"],
        ]),
      Fault(
        "上限を超えて書き、1 つの端末を読めない", commit, "excessive",
        tried: [["1": "snapshot", "2": "snapshot"]]),
      Fault(
        "引き継ぎに無い端末を読めない", commit, "unknown", tried: [["1": "snapshot", "2": "snapshot"]]),
      Fault(
        "書き込み側を受け継いだ孫を残して終わる", commit, "orphan",
        tried: [["1": "snapshot", "2": "snapshot"]]),
      Fault(
        "ghostty のコミットが違い、中身を表す値を名乗らない", "other", "none", tried: [["1": "vt", "2": "vt"]]),
    ]

    for (index, fault) in faults.enumerated() {
      let version = try fault.write(to: scratch("version-\(index)"))
      try requestSwap(to: version, from: requester)
      XCTAssertEqual(requester.refusedSwaps, index + 1, fault.name)
      XCTAssertEqual(try Fault.tried(by: version), fault.tried, fault.name)
    }

    let staying = try show(Self.other)
    let version = try XCTUnwrap(faults.last).write(to: scratch("version-staying"))
    try requestSwap(to: version, from: requester)
    XCTAssertEqual(requester.refusedSwaps, faults.count + 1, "ほかの接続が残っている")
    XCTAssertEqual(try Fault.tried(by: version), [], "ほかの接続が残っている")
    staying.send(.swapHost(executable: version.path))
    staying.type("typed\n")
    staying.waitForText("got typed")
    XCTAssertEqual(staying.unsupportedKinds, [Self.swapKind], "端末に結び付いた接続からの要求")
    let shown = try show(Self.counted)
    try openGate()
    pumpMain(until: { !shown.exits.isEmpty }, timeout: HostProcess.timeout, "シェルの終了が届く")
    try expectEveryLineOnce(on: shown)
  }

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

  func testAVersionReplacedWhileItIsBeingTriedIsRefused() throws {
    let current = ControlProcess.executable("orbe-terminal-host")
    let later = try codeHash(of: laterVersion(of: current))
    _ = try startHost()
    let requester = try requester()
    let commit = try XCTUnwrap(requester.ghosttyCommit)
    try show(Self.other, launching: .echo).close()
    let version = try Fault("起動した後に置き換わる", commit, "replaced", greetingAs: later, tried: [])
      .write(to: scratch("version"))
    let signing = codesign(["--force", "--sign", "-", version.path])
    XCTAssertEqual(signing.status, 0, signing.stderr)

    try requestSwap(to: version, from: requester)

    XCTAssertEqual(requester.refusedSwaps, 1)
    XCTAssertEqual(try Fault.tried(by: version), [])
    XCTAssertEqual(try codeHash(of: version), later, "前提: 試しの途中で置き換わっている")
    XCTAssertEqual(requester.version, try codeHash(of: current))
  }

  func testTheHostHasNoThreadThatABusyMacWouldLeaveUnscheduledAndStallTheSwap() throws {
    let host = try startHost()
    let requester = try requester()
    try show(Self.other, launching: .echo).close()
    let commit = try XCTUnwrap(requester.ghosttyCommit)
    let version = try Fault("引き継ぎを読めない", commit, "handover", tried: [])
      .write(to: scratch("version"))

    try requestSwap(to: version, from: requester)

    XCTAssertEqual(requester.refusedSwaps, 1)
    let priorities = host.threadPriorities
    XCTAssertGreaterThan(
      try XCTUnwrap(priorities.min()), Self.backgroundPriority, "スレッドの優先度: \(priorities)")
  }

  private var socket: URL { scratch("host.sock") }
  private var gate: URL { scratch("gate") }

  private func scratch(_ name: String) -> URL { TestScratch.caseDir.appendingPathComponent(name) }

  private func openGate() throws { try Data().write(to: gate) }

  private func startHost() throws -> HostProcess {
    try startHostProcess(["--state-dir", TestScratch.caseDir.path])
  }

  private func requester() throws -> HostPeer {
    let peer = try HostPeer.reaching(socket)
    pumpMain(until: { !peer.swapAnswers.isEmpty }, timeout: HostProcess.timeout, "名乗りが届く")
    return peer
  }

  private func show(_ id: TerminalID, launching launch: ShellLaunch? = nil) throws -> HostPeer {
    let peer = try HostPeer.reaching(socket)
    peer.send(launch.map { .launch($0, as: id) } ?? .open(id))
    peer.send(.requestScreen(size: nil, encoding: .vt))
    pumpMain(
      until: { peer.messages.contains(.screenEnd) }, timeout: HostProcess.timeout,
      "端末 \(id.rawValue) の画面が届く")
    return peer
  }

  private func requestSwap(to executable: URL, from peer: HostPeer) throws {
    let count = peer.swapAnswers.count
    peer.send(.swapHost(executable: executable.path))
    pumpMain(
      until: { peer.swapAnswers.count > count }, timeout: HostProcess.timeout, "入れ替えの答えが届く")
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

private struct Fault {
  let name: String
  let tried: [[String: String]]
  private let commit: String
  private let place: String
  private let executable: String

  init(
    _ name: String, _ commit: String, _ place: String, greetingAs executable: String = "",
    tried: [[String: String]]
  ) {
    self.name = name
    self.tried = tried
    self.commit = commit
    self.place = place
    self.executable = executable
  }

  func write(to file: URL) throws -> URL {
    let script = """
      #!/usr/bin/python3
      import json, os, socket, stat, sys, time
      commit, fault, executable = "\(commit)", "\(place)", "\(executable)"
      arguments = dict(zip(sys.argv[1::2], sys.argv[2::2]))
      running = os.path.dirname(sys.argv[0])
      lock = os.stat(running + "/terminal-host.lock")
      def record(content):
        with open(sys.argv[0] + ".tried", "a") as tried: print(json.dumps(content), file=tried)
      def is_taken(file):
        try: status = os.fstat(file)
        except OSError: return False
        return os.isatty(file) or stat.S_ISSOCK(status.st_mode) or os.path.samestat(status, lock)
      taken = [file for file in map(int, os.listdir("/dev/fd")) if is_taken(file)]
      if taken: record({"本物のロック・ソケット・PTY": str(taken)})
      if os.path.samefile(arguments["--state-dir"], running): record({"本物の state ディレクトリ": running})
      if "--check" not in arguments:
        if fault == "launch": sys.exit(1)
        if fault == "replaced": os.rename(os.path.dirname(sys.argv[0]) + "/later", sys.argv[0])
        listener = socket.socket(socket.AF_UNIX)
        listener.bind(arguments["--state-dir"] + "/host.sock")
        listener.listen()
        peer, _ = listener.accept()
        greeting = json.dumps({"ghosttyCommit": commit, "executable": executable or None}).encode()
        peer.sendall(bytes([129]) + len(greeting).to_bytes(4, "little") + greeting)
        if fault == "greeted": time.sleep(0.1)
        else: peer.recv(1)
        sys.exit()
      handover = os.pread(int(arguments["--handover"]), 1 << 26, 0)
      length = int.from_bytes(handover[:8], "little")
      terminals = json.loads(handover[8:8 + length])["terminals"]
      screens = {t["terminal"]: t.get("screen", {}).get("encoding", "none") for t in terminals}
      record(screens)
      report = open(int(arguments["--check"]), "w", buffering=1)
      if fault == "handover": sys.exit(1)
      if fault == "orphan":
        if os.fork() == 0:
          for _ in range(1200):
            if not os.path.exists(os.path.dirname(sys.argv[0]) + "/gate"): time.sleep(0.1)
        os._exit(1)
      if fault == "unknown":
        print("begin 99", file=report)
        sys.exit(1)
      kibibytes = {"verbose": 256, "excessive": 2048}.get(fault, 0)
      print(("-" * 1023 + "\\n") * kibibytes, file=report)
      is_unreadable = kibibytes > 0 or fault == "terminal"
      for terminal in screens:
        print("begin", terminal, file=report)
        if is_unreadable and terminal == 1: continue
        print("end", terminal, file=report)
      sys.exit(is_unreadable)
      """
    try script.write(to: file, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
    return file
  }

  static func tried(by executable: URL) throws -> [[String: String]] {
    let file = executable.appendingPathExtension("tried")
    guard FileManager.default.fileExists(atPath: file.path) else { return [] }
    return try String(contentsOf: file, encoding: .utf8).split(separator: "\n").map {
      try JSONDecoder().decode([String: String].self, from: Data($0.utf8))
    }
  }
}

extension HostPeer {
  fileprivate var swapAnswers: [HostMessage] {
    messages.filter { message in
      switch message {
      case .hello, .swapRefused: true
      default: false
      }
    }
  }

  fileprivate var refusedSwaps: Int {
    messages.count { message in
      if case .swapRefused(let reason) = message { return !reason.isEmpty }
      return false
    }
  }

  fileprivate var ghosttyCommit: String? {
    guard case .hello(let commit, _) = swapAnswers.first else { return nil }
    return commit
  }

  fileprivate var version: String? {
    messages.reduce(nil) { version, message in
      if case .hello(_, let executable) = message { return executable }
      return version
    }
  }

  fileprivate var state: TerminalState? {
    messages.lazy.compactMap { message in
      if case .state(let state) = message { return state }
      return nil
    }.first
  }
}
