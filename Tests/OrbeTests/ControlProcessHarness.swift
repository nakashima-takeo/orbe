import AppKit
import Darwin
import Foundation
import OrbePaths
import OrbeTestSupport
import XCTest

@testable import Orbe

final class ControlProcess {
  static let processTimeout: TimeInterval = 20
  static let tabSettleTimeout: TimeInterval = 15

  static var builtProductsDirectory: URL {
    Bundle(for: ControlProcess.self).bundleURL.deletingLastPathComponent()
  }

  static func executable(_ name: String) -> URL {
    builtProductsDirectory.appendingPathComponent(name, isDirectory: false)
  }

  @discardableResult
  static func stageBundle() throws -> URL {
    let resources = try XCTUnwrap(BundledResources.root, "同梱リソースの探索根が張られていない")
    let bin = resources.appendingPathComponent("bin", isDirectory: true)
    try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
    try stage(executable("orbe-cli"), as: bin.appendingPathComponent("orb"))
    try stage(executable("orbe-report"), as: bin.appendingPathComponent("orbe-report"))
    try stage(executable("orbe-request"), as: bin.appendingPathComponent("orbe-request"))
    try stage(executable("orbe-mcp"), as: bin.appendingPathComponent("orbe-mcp"))
    return resources
  }

  private static let repoRoot = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .deletingLastPathComponent()

  private static let sourcePluginPackage = repoRoot.appendingPathComponent("app/agent-plugin")

  private static let assembleAgentPlugin = repoRoot.appendingPathComponent(
    "scripts/assemble-agent-plugin.py")

  static func stagePlugin() throws -> URL {
    try stagePackage(root: "plugins")
  }

  static func stageCodexPlugin() throws -> URL {
    try stagePackage(root: "codex")
  }

  private static func stagePackage(root: String) throws -> URL {
    let resources = try XCTUnwrap(BundledResources.root, "同梱物の探索根がステージされていない")
    let bundled = resources.appendingPathComponent("agent-plugin", isDirectory: true)
    let channel = OrbePaths.channel == .release ? "release" : "dev"
    let assembled = run(
      URL(fileURLWithPath: "/usr/bin/python3"),
      [
        "-B", assembleAgentPlugin.path, sourcePluginPackage.path, bundled.path,
        "--channel", channel,
      ],
      env: ["PATH": "/usr/bin:/bin"])
    XCTAssertEqual(assembled.status, 0, "エージェントプラグインの組み立てに失敗しました。\(assembled.stderr)")
    let name = try XCTUnwrap(
      AgentPluginInstaller.pluginName(in: bundled), "プラグイン名を読み取れません。")
    let package = try XCTUnwrap(AgentPluginInstaller.materializeStablePlugin(), "実体化できない")
    return package.appendingPathComponent("\(root)/\(name)", isDirectory: true)
  }

  private static func stage(_ source: URL, as destination: URL) throws {
    try? FileManager.default.removeItem(at: destination)
    try FileManager.default.createSymbolicLink(at: destination, withDestinationURL: source)
  }

  let target: WindowController

  init(file: StaticString = #filePath, line: UInt = #line) {
    let expected = OrbePaths.listeningSocket(in: TestIsolation.stateDir)?.path
    XCTAssertEqual(
      ControlServer.shared.configuredSocketPath, expected,
      "制御ソケットの待受先が隔離先と一致しません", file: file, line: line)
    ControlServer.shared.prepareSocket()
    target = WindowController()
    ControlServer.shared.start(target)
    ControlServer.shared.queue.sync {}
    XCTAssertTrue(
      FileManager.default.fileExists(atPath: ControlServer.shared.socketPath),
      "制御ソケットの待受を確認できません", file: file, line: line)
  }

  func teardown() {
    ControlServer.shared.stop()
  }

  struct Outcome {
    let status: Int32
    let stdout: String
    let stderr: String
  }

  static func childEnv(_ extra: [String: String] = [:]) -> [String: String] {
    var env = ["PATH": "/usr/bin:/bin", OrbePaths.stateDirEnvVar: TestIsolation.stateDir.path]
    for (key, value) in extra { env[key] = value }
    return env
  }

  static func enclosingEnv(tab: String? = nil, jobWorkspace: String? = nil) -> [String: String] {
    let path = ControlServer.shared.configuredSocketPath
    XCTAssertFalse(path.isEmpty)
    var env = [OrbePaths.sockEnvVar: path]
    env["ORBE_TAB"] = tab
    env["ORBE_JOB_WORKSPACE"] = jobWorkspace
    return env
  }

  static var otherSocketPath: String {
    TestScratch.caseDir.appendingPathComponent("control.sock").path
  }

  static func run(
    _ executable: URL, _ args: [String], env: [String: String], stdin: String? = nil,
    cwd: String? = nil, file: StaticString = #filePath, line: UInt = #line
  ) -> Outcome {
    let process = Process()
    process.executableURL = executable
    process.arguments = args
    process.environment = env
    if let cwd { process.currentDirectoryURL = URL(fileURLWithPath: cwd) }
    let out = Pipe()
    let err = Pipe()
    let input = Pipe()
    process.standardOutput = out
    process.standardError = err
    process.standardInput = stdin == nil ? FileHandle.nullDevice : input

    var outData = Data()
    var errData = Data()
    let reads = DispatchGroup()
    reads.enter()
    DispatchQueue.global().async {
      outData = out.fileHandleForReading.readDataToEndOfFile()
      reads.leave()
    }
    reads.enter()
    DispatchQueue.global().async {
      errData = err.fileHandleForReading.readDataToEndOfFile()
      reads.leave()
    }
    var exited = false
    process.terminationHandler = { _ in DispatchQueue.main.async { exited = true } }

    if let stdin { input.fileHandleForWriting.write(Data(stdin.utf8)) }
    do {
      try process.run()
    } catch {
      XCTFail("\(executable.lastPathComponent) を起動できない: \(error)", file: file, line: line)
      return Outcome(status: -1, stdout: "", stderr: "")
    }
    if stdin != nil { try? input.fileHandleForWriting.close() }

    var readsDone = false
    reads.notify(queue: .main) { readsDone = true }
    if !waitUntil(processTimeout, { exited && readsDone }) {
      XCTFail(
        "\(executable.lastPathComponent) が \(processTimeout) 秒で終わらない"
          + "（main を塞ぐ待ち方をすると制御サーバの main hop が捌かれず相互デッドロックする）",
        file: file, line: line)
      process.terminate()
      _ = waitUntil(3) { exited && readsDone }
    }
    return Outcome(
      status: exited ? process.terminationStatus : -1,
      stdout: readsDone ? Self.text(outData) : "<読み取り未完>",
      stderr: readsDone ? Self.text(errData) : "<読み取り未完>")
  }

  private static func text(_ data: Data) -> String {
    String(data: data, encoding: .utf8) ?? "<非 UTF-8 \(data.count) バイト>"
  }

  static func orbWithoutServer(
    _ args: [String], env extra: [String: String] = [:],
    file: StaticString = #filePath, line: UInt = #line
  ) -> Outcome {
    XCTAssertFalse(
      FileManager.default.fileExists(
        atPath: TestIsolation.stateDir.appendingPathComponent("control.sock").path),
      "サーバが生きている状態で orbWithoutServer を呼んでいる（socket 前に落ちたことを測れない）",
      file: file, line: line)
    return run(executable("orbe-cli"), args, env: childEnv(extra), file: file, line: line)
  }

  @discardableResult
  func orb(
    _ args: [String], env extra: [String: String] = [:], stdin: String? = nil,
    cwd: String? = nil, file: StaticString = #filePath, line: UInt = #line
  ) -> Outcome {
    Self.run(
      Self.executable("orbe-cli"), args, env: Self.childEnv(extra), stdin: stdin, cwd: cwd,
      file: file, line: line)
  }

  func orbJSON(
    _ args: [String], cwd: String? = nil, file: StaticString = #filePath, line: UInt = #line
  ) -> [String: Any] {
    let outcome = orb(args + ["--json"], cwd: cwd, file: file, line: line)
    XCTAssertEqual(
      outcome.status, 0, "orb \(args.joined(separator: " ")) --json が失敗した: \(outcome.stderr)",
      file: file, line: line)
    guard let data = outcome.stdout.data(using: .utf8),
      let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    else {
      XCTFail(
        "orb \(args.joined(separator: " ")) --json の stdout が JSON オブジェクトでない: "
          + outcome.stdout, file: file, line: line)
      return [:]
    }
    return obj
  }

  private static func mcpRoundTrip(
    method: String, params: [String: Any], label: String,
    file: StaticString = #filePath, line: UInt = #line
  ) -> [String: Any]? {
    let request: [String: Any] = ["jsonrpc": "2.0", "id": 1, "method": method, "params": params]
    guard let data = try? JSONSerialization.data(withJSONObject: request),
      let requestLine = String(data: data, encoding: .utf8)
    else {
      XCTFail("\(label) を JSON へ直列化できない", file: file, line: line)
      return nil
    }
    let outcome = run(
      executable("orbe-mcp"), [], env: childEnv(), stdin: requestLine + "\n", file: file,
      line: line
    )
    guard let out = outcome.stdout.split(separator: "\n").first,
      let payload = out.data(using: .utf8),
      let obj = try? JSONSerialization.jsonObject(with: payload) as? [String: Any],
      let result = obj["result"] as? [String: Any]
    else {
      XCTFail(
        "orbe-mcp の \(label) 応答が読めない: \(outcome.stdout)\(outcome.stderr)", file: file,
        line: line)
      return nil
    }
    return result
  }

  func mcpCall(
    _ tool: String, _ arguments: [String: Any] = [:],
    file: StaticString = #filePath, line: UInt = #line
  ) -> (text: String, isError: Bool) {
    guard
      let result = Self.mcpRoundTrip(
        method: "tools/call", params: ["name": tool, "arguments": arguments],
        label: "tools/call（\(tool)）", file: file, line: line)
    else { return ("", true) }
    guard let content = result["content"] as? [[String: Any]],
      let text = content.first?["text"] as? String
    else {
      XCTFail("tools/call（\(tool)）の result に content が無い: \(result)", file: file, line: line)
      return ("", true)
    }
    return (text, result["isError"] as? Bool ?? false)
  }

  static func mcpToolsList(
    file: StaticString = #filePath, line: UInt = #line
  ) -> [[String: Any]] {
    guard
      let result = mcpRoundTrip(
        method: "tools/list", params: [:], label: "tools/list", file: file, line: line)
    else { return [] }
    guard let tools = result["tools"] as? [[String: Any]] else {
      XCTFail("tools/list の result に tools が無い: \(result)", file: file, line: line)
      return []
    }
    return tools
  }

  func mcpJSON(
    _ tool: String, _ arguments: [String: Any] = [:],
    file: StaticString = #filePath, line: UInt = #line
  ) -> [String: Any] {
    let call = mcpCall(tool, arguments, file: file, line: line)
    XCTAssertFalse(call.isError, "\(tool) が error を返した: \(call.text)", file: file, line: line)
    guard let data = call.text.data(using: .utf8),
      let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    else {
      XCTFail("\(tool) の本文が JSON オブジェクトでない: \(call.text)", file: file, line: line)
      return [:]
    }
    return obj
  }
}

extension OrbeTestCase {
  func prepareControlSocket(file: StaticString = #filePath, line: UInt = #line) {
    ControlServer.shared.prepareSocket()
    addTeardownBlock { ControlServer.shared.stop() }
    XCTAssertFalse(ControlServer.shared.socketPath.isEmpty, file: file, line: line)
  }

  func startControlProcess(
    workspaces names: [String] = ["main", "background"],
    file: StaticString = #filePath, line: UInt = #line
  ) throws -> ControlProcess {
    try ControlProcess.stageBundle()
    let fixture = WorkspacesFile(
      version: WorkspacePersistence.version, activeWorkspace: 0,
      workspaces: names.map {
        WorkspaceState(
          name: $0, rootPath: "/tmp", activeTab: 0,
          tabs: [TabState(cwd: "/tmp", agent: nil, explicitTitle: nil)])
      })
    try JSONEncoder().encode(fixture).write(to: workspacesFile())
    let control = ControlProcess()
    addTeardownBlock { control.teardown() }
    return control
  }
}
