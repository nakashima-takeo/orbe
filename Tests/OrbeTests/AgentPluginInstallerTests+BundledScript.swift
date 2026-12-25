import OrbeTestSupport
import XCTest

@testable import Orbe

extension AgentPluginInstallerTests {
  private static let bundledInstallScript = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent("app/agent-plugin/install.sh")

  private static let cut: TimeInterval = 0.3
  private static let long: TimeInterval = 120
  private static let hang = "exec sleep 60"

  private enum ClaudeCommand {
    case register, list, install

    var call: String {
      switch self {
      case .register: "plugin marketplace add"
      case .list: "plugin list"
      case .install: "plugin install"
      }
    }
  }

  private func runCuttingClaude(
    _ stopped: ClaudeCommand, prelude: String = AgentPluginInstallerTests.hang, ready: URL? = nil,
    marks: [URL] = []
  ) throws -> (log: [String], calls: [String]) {
    var limit = Self.cut
    var run: (log: [String], calls: [String]) = ([], [])
    for _ in 0..<5 {
      for file in [pkg.appendingPathComponent("claude-calls.log")] + marks {
        try? FileManager.default.removeItem(at: file)
      }
      run = try runBundledInstaller(
        claudeList: "No plugins installed.\n",
        registerPrelude: stopped == .register ? prelude : "",
        listPrelude: stopped == .list ? prelude : "",
        installPrelude: stopped == .install ? prelude : "",
        limits: .init(
          register: stopped == .register ? limit : Self.long,
          list: stopped == .list ? limit : Self.long,
          install: stopped == .install ? limit : Self.long))
      let staged =
        ready.map { FileManager.default.fileExists(atPath: $0.path) }
        ?? run.calls.contains { $0.hasPrefix(stopped.call) }
      if staged { break }
      limit *= 2
    }
    return run
  }

  private func placeFakeCLI(_ name: String, body: String) throws {
    let bin = pkg.appendingPathComponent("bin")
    try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
    let cli = bin.appendingPathComponent(name)
    try """
    #!/bin/sh
    [ -n "$ORBE_FAKE_CLI_PRIME" ] && exit 0
    echo "$*" >> "\(pkg.appendingPathComponent("\(name)-calls.log").path)"
    \(body)
    """.write(to: cli, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: cli.path)
    let prime = Process()
    prime.executableURL = cli
    prime.environment = ["ORBE_FAKE_CLI_PRIME": "1"]
    try prime.run()
    prime.waitUntilExit()
    XCTAssertEqual(prime.terminationStatus, 0, "偽の \(name) の初回の起動")
  }

  private func calls(of name: String) -> [String] {
    ((try? String(contentsOf: pkg.appendingPathComponent("\(name)-calls.log"), encoding: .utf8))
      ?? "").split(separator: "\n").map(String.init)
  }

  private func runBundledScript(
    commands: [String] = AgentCatalog.supported,
    limits: AgentPluginInstaller.TimeLimits = .init(),
    whileRunning: (Process) throws -> Void = { _ in }
  ) throws -> [String] {
    try runInstaller(
      script: String(contentsOf: Self.bundledInstallScript, encoding: .utf8),
      commands: commands,
      shellPATH: "\(pkg.appendingPathComponent("bin").path):/usr/bin:/bin", limits: limits,
      whileRunning: whileRunning)
  }

  private func runBundledInstaller(
    claudeList list: String = "", listStatus: Int32 = 0, registerPrelude: String = "",
    listPrelude: String = "", installPrelude: String = "",
    limits: AgentPluginInstaller.TimeLimits = .init(),
    whileRunning: (Process) throws -> Void = { _ in }
  ) throws -> (log: [String], calls: [String]) {
    let listed = pkg.appendingPathComponent("claude-list.txt")
    try Data(list.utf8).write(to: listed)
    try placeFakeCLI(
      "claude",
      body: """
        case "$1 $2" in
        "plugin marketplace")
        \(registerPrelude)
        ;;
        "plugin list")
        \(listPrelude)
        cat "\(listed.path)"; exit \(listStatus)
        ;;
        "plugin install")
        \(installPrelude)
        ;;
        esac
        exit 0
        """)
    let log = try runBundledScript(limits: limits, whileRunning: whileRunning)
    return (log, calls(of: "claude"))
  }

  func testUnreadableClaudeListIsAnErrorWithoutInstalling() throws {
    let run = try runBundledInstaller(claudeList: "", listStatus: 1)
    XCTAssertTrue(run.log.contains("ng claude"), "\(run.log)")
    XCTAssertFalse(run.calls.contains { $0.hasPrefix("plugin install") }, "\(run.calls)")
  }

  func testClaudeListShowingThePluginIsUnchangedEvenWhenTheListFails() throws {
    let run = try runBundledInstaller(
      claudeList: "  ❯ orbe-agent@orbe-agent\n    Status: ✘ disabled\n", listStatus: 1)
    XCTAssertTrue(run.log.contains("ok claude"), "\(run.log)")
    XCTAssertFalse(run.calls.contains { $0.hasPrefix("plugin install") }, "\(run.calls)")
  }

  func testCompleteClaudeListWithoutThePluginInstallsIt() throws {
    let run = try runBundledInstaller(claudeList: "No plugins installed.\n", listStatus: 0)
    XCTAssertTrue(run.log.contains("ok claude"), "\(run.log)")
    XCTAssertTrue(run.calls.contains("plugin install orbe-agent@orbe-agent"), "\(run.calls)")
  }

  func testClaudeRegisterPastItsTimeLimitIsCutOffAndTheInstallGoesOn() throws {
    let run = try runCuttingClaude(.register)
    XCTAssertTrue(run.calls.contains { $0.hasPrefix("plugin marketplace add") }, "\(run.calls)")
    XCTAssertTrue(run.log.contains("ok claude"), "\(run.log)")
    XCTAssertTrue(run.calls.contains("plugin install orbe-agent@orbe-agent"), "\(run.calls)")
  }

  func testClaudeInstallPastItsTimeLimitIsCutOffAndAnError() throws {
    let run = try runCuttingClaude(.install)
    XCTAssertTrue(run.calls.contains("plugin install orbe-agent@orbe-agent"), "\(run.calls)")
    XCTAssertTrue(run.log.contains("ng claude"), "\(run.log)")
  }

  func testClaudeListCutOffIsAnErrorEvenWhenTheCLIExitsZero() throws {
    let ready = pkg.appendingPathComponent("ready")
    let trapped = pkg.appendingPathComponent("trapped")
    let run = try runCuttingClaude(
      .list,
      prelude: """
        trap '' ALRM
        trap ': > "\(trapped.path)"; kill $! 2>/dev/null; exit 0' TERM
        : > "\(ready.path)"
        sleep 60 &
        wait
        """,
      ready: ready, marks: [ready, trapped])
    XCTAssertTrue(
      FileManager.default.fileExists(atPath: ready.path), "どの回も、偽の claude が trap を置く前に打ち切られた")
    XCTAssertTrue(
      FileManager.default.fileExists(atPath: trapped.path), "一覧が SIGTERM を受けて 0 で終わっていない")
    XCTAssertTrue(run.log.contains("ng claude"), "\(run.log)")
    XCTAssertFalse(run.calls.contains { $0.hasPrefix("plugin install") }, "\(run.calls)")
  }

  func testCodexNotDisabledIsReinstalled() throws {
    try placeFakeCLI(
      "codex",
      body: """
        if [ "$1 $2" = "plugin list" ]; then
          echo '{"installed":[{"pluginId":"orbe-agent@orbe-agent","enabled":true}]}'
        fi
        exit 0
        """)
    let log = try runBundledScript()
    XCTAssertTrue(log.contains("ok codex"), "\(log)")
    XCTAssertEqual(
      calls(of: "codex"),
      [
        "plugin marketplace add \(pkg.path)", "plugin list --json --marketplace orbe-agent",
        "plugin add orbe-agent@orbe-agent",
      ])
  }

  func testAgyIsReinstalledFromThePluginDirectory() throws {
    try placeFakeCLI("agy", body: "exit 0")
    let log = try runBundledScript()
    XCTAssertTrue(log.contains("ok agy"), "\(log)")
    XCTAssertEqual(calls(of: "agy"), ["plugin install \(pkg.path)/plugins/orbe-agent"])
  }

  func testBundledScriptRunsOnlySpecifiedCLIsAndReportsUnknownCLIAsError() throws {
    try placeFakeCLI(
      "claude",
      body: """
        if [ "$1 $2" = "plugin list" ]; then
          echo "No plugins installed."
        fi
        exit 0
        """)
    try placeFakeCLI(
      "codex",
      body: """
        if [ "$1 $2" = "plugin list" ]; then
          echo '{"installed":[{"pluginId":"orbe-agent@orbe-agent","enabled":true}]}'
        fi
        exit 0
        """)
    try placeFakeCLI("agy", body: "exit 0")

    let log = try runBundledScript(commands: ["codex", "unknown", "agy"])

    XCTAssertEqual(
      log, ["start codex", "ok codex", "ng unknown", "start agy", "ok agy", "complete"])
    XCTAssertEqual(calls(of: "claude"), [], "未指定の claude は実行されない")
    XCTAssertTrue(calls(of: "codex").contains("plugin add orbe-agent@orbe-agent"))
    XCTAssertEqual(calls(of: "agy"), ["plugin install \(pkg.path)/plugins/orbe-agent"])
  }

  func testBundledScriptFailsWithoutRunningAnyCLIWhenCommandsOmitted() throws {
    try placeFakeCLI("claude", body: "exit 0")
    try placeFakeCLI("codex", body: "exit 0")
    try placeFakeCLI("agy", body: "exit 0")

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
