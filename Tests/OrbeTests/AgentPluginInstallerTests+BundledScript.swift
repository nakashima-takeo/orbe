import Darwin
import XCTest

@testable import Orbe

extension AgentPluginInstallerTests {
  private static let bundledInstallScript = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent("app/agent-plugin/install.sh")

  private static let cut: TimeInterval = 0.3
  private static let long: TimeInterval = 120

  enum InstallStep {
    case register, list, install
  }

  private func unresponsiveCommand(ignoringTerm: Bool) -> String {
    """
    exec perl -MFcntl=:flock -e '
      use POSIX qw(SIG_SETMASK SIGTERM sigprocmask);
      my ($dir, $ignoreTerm) = @ARGV;
      sub mark { open my $file, ">", "$dir/$_[0]" or die $! }
      open my $lock, ">>", "$dir/lock" or die $!;
      flock($lock, LOCK_EX | LOCK_NB) or die $!;
      $SIG{ALRM} = "IGNORE";
      $SIG{TERM} = sub { mark("termed"); exit 0 unless $ignoreTerm };
      if ($ignoreTerm) {
        my $set = POSIX::SigSet->new();
        $set->fillset();
        $set->delset(SIGTERM);
        sigprocmask(SIG_SETMASK, $set) or die "sigprocmask: $!";
      }
      mark("ready");
      my $deadline = time + 15;
      while ((my $remaining = $deadline - time) > 0) { sleep $remaining }
      mark("survived");
    ' "\(pkg.path)" \(ignoringTerm ? 1 : 0)
    """
  }

  func runWithUnresponsiveCLI(
    _ cli: String, at step: InstallStep, ignoringTerm: Bool = false,
    file: StaticString = #filePath, line: UInt = #line
  ) throws -> (log: [String], calls: [String]) {
    let waitForTerm = unresponsiveCommand(ignoringTerm: ignoringTerm)
    let list = cli == "codex" ? #"echo '{"installed":[]}'"# : "echo 'No plugins installed.'"
    try placeFakeCLI(
      cli, register: step == .register ? waitForTerm : "exit 0",
      list: step == .list ? "\(list)\n\(waitForTerm)" : list,
      install: step == .install ? waitForTerm : "exit 0")

    let manager = FileManager.default
    let ready = pkg.appendingPathComponent("ready")
    let termed = pkg.appendingPathComponent("termed")
    let survived = pkg.appendingPathComponent("survived")
    let marks = [ready, termed, survived, callLog(for: cli)]
    var limit = Self.cut
    var log: [String] = []
    var readyAtCompletion = false
    for _ in 0..<5 {
      for url in marks where manager.fileExists(atPath: url.path) {
        try manager.removeItem(at: url)
      }
      let start = ContinuousClock.now
      log = try runBundledScript(
        commands: [cli],
        limits: .init(
          register: step == .register ? limit : Self.long,
          list: step == .list ? limit : Self.long,
          install: step == .install ? limit : Self.long))
      let elapsed = start.duration(to: .now)
      readyAtCompletion = manager.fileExists(atPath: ready.path)
      guard readyAtCompletion else {
        limit *= 2
        continue
      }
      if ignoringTerm {
        XCTAssertGreaterThanOrEqual(
          elapsed, .seconds(limit + 2), "\(cli) の強制終了までの猶予", file: file, line: line)
      }
      break
    }

    XCTAssertTrue(readyAtCompletion, "\(cli) の起動完了", file: file, line: line)
    let lock = try FileHandle(forUpdating: pkg.appendingPathComponent("lock"))
    let releasedAtCompletion = flock(lock.fileDescriptor, LOCK_EX | LOCK_NB) == 0
    if !releasedAtCompletion && errno == EWOULDBLOCK {
      _ = flock(lock.fileDescriptor, LOCK_EX)
    }
    try lock.close()
    XCTAssertTrue(releasedAtCompletion, "install.sh 完了時の \(cli) のロック解放", file: file, line: line)
    XCTAssertTrue(
      manager.fileExists(atPath: termed.path), "\(cli) の SIGTERM 受信", file: file, line: line)
    XCTAssertFalse(
      manager.fileExists(atPath: survived.path),
      "\(cli) の自発終了時はロック解放前に survived を作成します。順序を変更した場合は確認時点を再検証してください。",
      file: file, line: line)
    return (log, calls(of: cli))
  }

  private func callLog(for cli: String) -> URL {
    pkg.appendingPathComponent("\(cli)-calls.log")
  }

  func placeFakeCLI(
    _ name: String, register: String = "exit 0", list: String = "exit 0", install: String = "exit 0"
  ) throws {
    let bin = pkg.appendingPathComponent("bin")
    try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
    let cli = bin.appendingPathComponent(name)
    try """
    #!/bin/sh
    [ -n "$ORBE_FAKE_CLI_PRIME" ] && exit 0
    echo "$*" >> "\(callLog(for: name).path)"
    case "$1 $2" in
      "plugin marketplace") \(register) ;;
      "plugin list") \(list) ;;
      "plugin install"|"plugin add") \(install) ;;
      *) exit 1 ;;
    esac
    """.write(to: cli, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: cli.path)
    let prime = Process()
    prime.executableURL = cli
    prime.environment = ["ORBE_FAKE_CLI_PRIME": "1"]
    try prime.run()
    prime.waitUntilExit()
    XCTAssertEqual(prime.terminationStatus, 0, "偽の \(name) の初回の起動")
  }

  func calls(of name: String) -> [String] {
    ((try? String(contentsOf: callLog(for: name), encoding: .utf8)) ?? "")
      .split(separator: "\n").map(String.init)
  }

  func runBundledScript(
    commands: [String], limits: AgentPluginInstaller.TimeLimits = .init()
  ) throws -> [String] {
    try runInstaller(
      script: String(contentsOf: Self.bundledInstallScript, encoding: .utf8),
      commands: commands,
      shellPATH: "\(pkg.appendingPathComponent("bin").path):/usr/bin:/bin", limits: limits)
  }

  func runWithPluginList(
    _ cli: String, list: String, listStatus: Int32 = 0, installStatus: Int32 = 0
  ) throws -> (log: [String], calls: [String]) {
    let listed = pkg.appendingPathComponent("\(cli)-list.txt")
    try Data(list.utf8).write(to: listed)
    try placeFakeCLI(
      cli, list: "cat \"\(listed.path)\"; exit \(listStatus)", install: "exit \(installStatus)")
    let log = try runBundledScript(commands: [cli])
    return (log, calls(of: cli))
  }

  func testUnreadableClaudeListIsAnErrorWithoutInstalling() throws {
    let run = try runWithPluginList("claude", list: "", listStatus: 1)
    XCTAssertTrue(run.log.contains("ng claude"), "\(run.log)")
    XCTAssertFalse(run.calls.contains { $0.hasPrefix("plugin install") }, "\(run.calls)")
  }

  func testClaudeListShowingThePluginIsUnchangedEvenWhenTheListFails() throws {
    let run = try runWithPluginList(
      "claude", list: "  ❯ orbe-agent@orbe-agent\n    Status: ✘ disabled\n", listStatus: 1)
    XCTAssertTrue(run.log.contains("ok claude"), "\(run.log)")
    XCTAssertFalse(run.calls.contains { $0.hasPrefix("plugin install") }, "\(run.calls)")
  }

  func testCompleteClaudeListWithoutThePluginInstallsIt() throws {
    let run = try runWithPluginList("claude", list: "No plugins installed.\n")
    XCTAssertTrue(run.log.contains("ok claude"), "\(run.log)")
    XCTAssertTrue(run.calls.contains("plugin install orbe-agent@orbe-agent"), "\(run.calls)")
  }

  func testClaudeRegisterPastItsTimeLimitIsCutOffAndTheInstallGoesOn() throws {
    let run = try runWithUnresponsiveCLI("claude", at: .register)
    XCTAssertTrue(run.calls.contains { $0.hasPrefix("plugin marketplace add") }, "\(run.calls)")
    XCTAssertTrue(run.log.contains("ok claude"), "\(run.log)")
    XCTAssertTrue(run.calls.contains("plugin install orbe-agent@orbe-agent"), "\(run.calls)")
  }

  func testClaudeInstallPastItsTimeLimitIsCutOffAndAnError() throws {
    let run = try runWithUnresponsiveCLI("claude", at: .install)
    XCTAssertTrue(run.calls.contains("plugin install orbe-agent@orbe-agent"), "\(run.calls)")
    XCTAssertTrue(run.log.contains("ng claude"), "\(run.log)")
  }

  func testClaudeListCutOffIsAnErrorEvenWhenTheCLIExitsZero() throws {
    let run = try runWithUnresponsiveCLI("claude", at: .list)
    XCTAssertTrue(run.log.contains("ng claude"), "\(run.log)")
    XCTAssertFalse(run.calls.contains { $0.hasPrefix("plugin install") }, "\(run.calls)")
  }

  func testBundledScriptRunsOnlySpecifiedCLIsAndReportsUnknownCLIAsError() throws {
    try placeFakeCLI("claude", list: "echo 'No plugins installed.'")
    try placeFakeCLI("codex", list: #"echo '{"installed":[]}'"#)
    try placeFakeCLI("agy")

    let log = try runBundledScript(commands: ["codex", "unknown", "agy"])

    XCTAssertEqual(
      log, ["start codex", "ok codex", "ng unknown", "start agy", "ok agy", "complete"])
    XCTAssertEqual(calls(of: "claude"), [], "未指定の claude は実行されない")
    XCTAssertTrue(calls(of: "codex").contains("plugin add orbe-agent@orbe-agent"))
    XCTAssertEqual(calls(of: "agy"), ["plugin install \(pkg.path)/plugins/orbe-agent"])
  }

  func testBundledScriptFailsWithoutRunningAnyCLIWhenCommandsOmitted() throws {
    try placeFakeCLI("claude")
    try placeFakeCLI("codex")
    try placeFakeCLI("agy")

    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/sh")
    process.arguments = [
      Self.bundledInstallScript.path, pkg.path, "orbe-agent", "30", "15", "60",
    ]
    var env = ProcessInfo.processInfo.environment
    env["PATH"] = "\(pkg.appendingPathComponent("bin").path):/usr/bin:/bin"
    process.environment = env
    process.standardInput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    let stdout = Pipe()
    process.standardOutput = stdout

    try process.run()
    process.waitUntilExit()

    XCTAssertNotEqual(process.terminationStatus, 0, "対象 CLI 省略はエラー終了する")
    XCTAssertEqual(stdout.fileHandleForReading.readDataToEndOfFile(), Data())
    XCTAssertEqual(calls(of: "claude"), [])
    XCTAssertEqual(calls(of: "codex"), [])
    XCTAssertEqual(calls(of: "agy"), [])
  }
}
