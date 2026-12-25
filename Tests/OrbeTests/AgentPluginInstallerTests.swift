import OrbeTestSupport
import XCTest

@testable import Orbe

final class AgentPluginInstallerTests: OrbeTestCase {
  var pkg: URL!

  override func setUpWithError() throws {
    pkg = TestScratch.caseDir
      .appendingPathComponent("AgentPluginInstallerTests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: pkg, withIntermediateDirectories: true)
  }

  private func makePluginsDir(subdirectories: [String] = []) throws {
    let plugins = pkg.appendingPathComponent("plugins")
    try FileManager.default.createDirectory(at: plugins, withIntermediateDirectories: true)
    for name in subdirectories {
      try FileManager.default.createDirectory(
        at: plugins.appendingPathComponent(name), withIntermediateDirectories: true)
    }
  }

  func testMissingOrEmptyPluginsDirectoryIsNil() throws {
    XCTAssertNil(AgentPluginInstaller.pluginName(in: pkg), "plugins/ が無い")
    try makePluginsDir()
    XCTAssertNil(AgentPluginInstaller.pluginName(in: pkg), "plugins/ が空")
  }

  func testMultipleSubdirectoriesAreNil() throws {
    try makePluginsDir(subdirectories: ["orbe-agent", "orbe-agent-dev"])
    XCTAssertNil(AgentPluginInstaller.pluginName(in: pkg))
  }

  func testSoleFileIsNil() throws {
    try makePluginsDir()
    try Data().write(to: pkg.appendingPathComponent("plugins/README"))
    XCTAssertNil(AgentPluginInstaller.pluginName(in: pkg))
  }

  func testHiddenFilesAreIgnored() throws {
    try makePluginsDir(subdirectories: ["orbe-agent-dev"])
    try Data().write(to: pkg.appendingPathComponent("plugins/.DS_Store"))
    XCTAssertEqual(AgentPluginInstaller.pluginName(in: pkg), "orbe-agent-dev")
  }

  func testDigestTracksContentsPathsAndHiddenFiles() throws {
    try write("codex/orbe-agent-dev/.codex-plugin/plugin.json", "{}")
    try write("plugins/orbe-agent-dev/channel", "dev.orbe.app.dev\n")
    let base = try XCTUnwrap(AgentPluginInstaller.digest(of: pkg))

    try write("plugins/orbe-agent-dev/channel", "dev.orbe.app\n")
    XCTAssertNotEqual(AgentPluginInstaller.digest(of: pkg), base, "刻印の中身")
    try write("plugins/orbe-agent-dev/channel", "dev.orbe.app.dev\n")
    XCTAssertEqual(AgentPluginInstaller.digest(of: pkg), base)

    try write("codex/orbe-agent-dev/.codex-plugin/plugin.json", #"{"mcpServers":{}}"#)
    XCTAssertNotEqual(AgentPluginInstaller.digest(of: pkg), base, "隠しディレクトリの中の定義")
    try write("codex/orbe-agent-dev/.codex-plugin/plugin.json", "{}")

    try FileManager.default.moveItem(
      at: pkg.appendingPathComponent("plugins/orbe-agent-dev"),
      to: pkg.appendingPathComponent("plugins/orbe-agent"))
    XCTAssertNotEqual(AgentPluginInstaller.digest(of: pkg), base, "名前（ディレクトリ名）")
  }

  private func write(_ rel: String, _ text: String) throws {
    let url = pkg.appendingPathComponent(rel)
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(text.utf8).write(to: url)
  }

  func runInstaller(
    script: String?, commands: [String] = AgentCatalog.supported,
    shellPATH: String = "/usr/bin:/bin",
    limits: AgentPluginInstaller.TimeLimits = .init(),
    whileRunning: (Process) throws -> Void = { _ in }
  ) throws -> [String] {
    if let script {
      try script.write(
        to: pkg.appendingPathComponent("install.sh"), atomically: true, encoding: .utf8)
    }
    var log: [String] = []
    let done = expectation(description: "install.sh complete")
    let process = try XCTUnwrap(
      AgentPluginInstaller.run(
        pluginDir: pkg, pluginName: "orbe-agent", commands: commands, shellPATH: shellPATH,
        limits: limits,
        onEvent: { event in
          switch event {
          case .start(let cli): log.append("start \(cli)")
          case .done(let cli, let ok): log.append("\(ok ? "ok" : "ng") \(cli)")
          case .skip(let cli): log.append("skip \(cli)")
          }
        },
        onComplete: {
          log.append("complete")
          done.fulfill()
        }))
    try whileRunning(process)
    wait(for: [done], timeout: 30)
    return log
  }

  func testAllLinesArriveBeforeCompletion() throws {
    let count = 5000
    let log = try runInstaller(
      script: """
        i=1
        while [ $i -le \(count) ]; do
          echo "installed cli$i"
          i=$((i + 1))
        done
        """)
    XCTAssertEqual(log.count, count + 1)
    XCTAssertEqual(log.first, "ok cli1")
    XCTAssertEqual(log[count - 1], "ok cli\(count)")
    XCTAssertEqual(log.last, "complete")
  }

  func testLineWrittenAfterExitStillArrivesBeforeCompletion() throws {
    let gate = pkg.appendingPathComponent("gate")
    let log = try runInstaller(
      script: """
        echo "start agy"
        (
          end=$(( $(date +%s) + 60 ))
          while [ ! -e "\(gate.path)" ] && [ "$(date +%s)" -lt "$end" ]; do sleep 0.05; done
          echo "error agy"
        ) &
        """,
      whileRunning: { process in
        pumpMain(until: { !process.isRunning }, "install.sh の終了")
        FileManager.default.createFile(atPath: gate.path, contents: nil)
      })
    XCTAssertEqual(log, ["start agy", "ng agy", "complete"])
  }

  func testTrailingLineWithoutNewlineArrives() throws {
    let log = try runInstaller(
      script: """
        echo "start agy"
        printf "error agy"
        """)
    XCTAssertEqual(log, ["start agy", "ng agy", "complete"])
  }

  func testMissingScriptStillCompletes() throws {
    XCTAssertEqual(try runInstaller(script: nil), ["complete"])
  }
}
