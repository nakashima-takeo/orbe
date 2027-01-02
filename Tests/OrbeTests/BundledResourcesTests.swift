import OrbeTestSupport
import XCTest

@testable import Orbe

final class BundledResourcesTests: OrbeTestCase {
  private var tmp: URL!

  override func setUpWithError() throws {
    try super.setUpWithError()
    tmp = TestScratch.caseDir.appendingPathComponent("bundles", isDirectory: true)
    try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
  }

  func testNilRootResolvesNothing() {
    BundledResources.root = nil
    assertNothingResolves("root が無いのに所在を返した利用側がある")
  }

  func testRootWithoutBundledItemsResolvesNothing() {
    BundledResources.root = tmp
    assertNothingResolves("同梱物が無いのに所在を返した利用側がある")
  }

  func testSwappingRootMovesEveryResolution() throws {
    let first = try makeBundleLayout(named: "first")
    let second = try makeBundleLayout(named: "second")
    BundledResources.root = first
    assertEverythingResolves(under: first)
    BundledResources.root = second
    assertEverythingResolves(under: second)
  }

  func testNonExecutableInstallScriptIsNotAPluginDir() throws {
    let root = try makeBundleLayout(named: "app")
    try setPermissions(0o644, at: root.appendingPathComponent("agent-plugin/install.sh"))
    BundledResources.root = root
    XCTAssertNil(
      AgentPluginInstaller.bundledPluginDir, "install.sh が非実行可能なら同梱プラグインと見なさない")
  }

  func testMissingZshenvIsNotAShimDir() throws {
    let root = try makeBundleLayout(named: "app")
    try FileManager.default.removeItem(at: root.appendingPathComponent("zsh/.zshenv"))
    BundledResources.root = root
    XCTAssertNil(CompletionShim.directoryPath, ".zshenv が無いなら shim dir と見なさない")
  }

  func testMissingWidgetFileIsNotAShimDir() throws {
    let root = try makeBundleLayout(named: "app")
    try FileManager.default.removeItem(at: root.appendingPathComponent("zsh/orbe-completion.zsh"))
    BundledResources.root = root
    XCTAssertNil(CompletionShim.directoryPath, "orbe-completion.zsh が無いなら shim dir と見なさない")
  }

  func testBinAsFileIsNotABinDir() throws {
    let root = tmp.appendingPathComponent("app", isDirectory: true)
    try write(root.appendingPathComponent("bin"))
    BundledResources.root = root
    XCTAssertNil(OrbeRuntimeEnv.bundledBinDir, "bin がディレクトリでなければ PATH へ前置しない")
  }

  func testNonExecutableReportBinaryIsNilButBinDirRemains() throws {
    let root = try makeBundleLayout(named: "app")
    try setPermissions(0o644, at: root.appendingPathComponent("bin/orbe-report"))
    BundledResources.root = root
    XCTAssertNil(OrbeRuntimeEnv.reportBinaryPath, "orbe-report が非実行可能なら env へ注入しない")
    XCTAssertEqual(
      OrbeRuntimeEnv.bundledBinDir, root.appendingPathComponent("bin").path,
      "orbe-report の実行権と bin/ の存在は独立した条件")
  }

  func testPrependPutsBundledBinBeforeExistingPath() throws {
    let root = try makeBundleLayout(named: "app")
    BundledResources.root = root
    var env = ["PATH": "/usr/bin:/bin"]
    OrbeRuntimeEnv.prependBundledBin(to: &env)
    XCTAssertEqual(
      env["PATH"], "\(root.appendingPathComponent("bin").path):/usr/bin:/bin",
      "既存 PATH を保持したまま同梱 bin を先頭へ前置する")
  }

  func testPrependFallsBackToProcessPathWhenEnvHasNone() throws {
    let root = try makeBundleLayout(named: "app")
    let processPath = try XCTUnwrap(
      ProcessInfo.processInfo.environment["PATH"], "テストプロセスに PATH が無い")
    BundledResources.root = root
    var env: [String: String] = [:]
    OrbeRuntimeEnv.prependBundledBin(to: &env)
    XCTAssertEqual(
      env["PATH"], "\(root.appendingPathComponent("bin").path):\(processPath)",
      "env に PATH が無ければ本プロセスの PATH を土台に前置する")
  }

  func testPrependIsNoOpWithoutBundle() {
    BundledResources.root = tmp
    var env = ["PATH": "/usr/bin:/bin"]
    OrbeRuntimeEnv.prependBundledBin(to: &env)
    XCTAssertEqual(env["PATH"], "/usr/bin:/bin", "同梱 bin が無ければ PATH を変えない")
  }

  func testPrependAddsNoPathKeyWithoutBundle() {
    BundledResources.root = tmp
    var env: [String: String] = [:]
    OrbeRuntimeEnv.prependBundledBin(to: &env)
    XCTAssertNil(env["PATH"], "同梱 bin が無ければ PATH キーを生やさない")
  }

  private func makeBundleLayout(named name: String) throws -> URL {
    let root = tmp.appendingPathComponent(name, isDirectory: true)
    try write(root.appendingPathComponent("agent-plugin/install.sh"), permissions: 0o755)
    try write(root.appendingPathComponent("completion-engine.js"))
    try write(root.appendingPathComponent("relay/worker.js"))
    try write(root.appendingPathComponent("zsh/.zshenv"))
    try write(root.appendingPathComponent("zsh/orbe-completion.zsh"))
    try write(root.appendingPathComponent("bin/orbe-report"), permissions: 0o755)
    try write(root.appendingPathComponent("bin/orbe-mcp"), permissions: 0o755)
    try write(root.appendingPathComponent("bin/orb"), permissions: 0o755)
    return root
  }

  private func write(_ url: URL, permissions: Int = 0o644) throws {
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    FileManager.default.createFile(
      atPath: url.path, contents: Data(), attributes: [.posixPermissions: permissions])
  }

  private func setPermissions(_ permissions: Int, at url: URL) throws {
    try FileManager.default.setAttributes([.posixPermissions: permissions], ofItemAtPath: url.path)
  }

  private func resolved() -> [(name: String, path: String?)] {
    [
      ("AgentPluginInstaller.bundledPluginDir", AgentPluginInstaller.bundledPluginDir?.path),
      ("CompletionEngine.bundlePath", CompletionEngine.bundlePath),
      ("CompletionShim.directoryPath", CompletionShim.directoryPath),
      ("OrbeRuntimeEnv.reportBinaryPath", OrbeRuntimeEnv.reportBinaryPath),
      ("OrbeRuntimeEnv.mcpBinaryPath", OrbeRuntimeEnv.mcpBinaryPath),
      ("OrbeRuntimeEnv.bundledBinDir", OrbeRuntimeEnv.bundledBinDir),
      ("RelayProgram.bundledDirectory", RelayProgram.bundledDirectory?.path),
    ]
  }

  private func expected(under root: URL) -> [String: String] {
    [
      "AgentPluginInstaller.bundledPluginDir": root.appendingPathComponent("agent-plugin").path,
      "CompletionEngine.bundlePath": root.appendingPathComponent("completion-engine.js").path,
      "CompletionShim.directoryPath": root.appendingPathComponent("zsh").path,
      "OrbeRuntimeEnv.reportBinaryPath": root.appendingPathComponent("bin/orbe-report").path,
      "OrbeRuntimeEnv.mcpBinaryPath": root.appendingPathComponent("bin/orbe-mcp").path,
      "OrbeRuntimeEnv.bundledBinDir": root.appendingPathComponent("bin").path,
      "RelayProgram.bundledDirectory": root.appendingPathComponent("relay").path,
    ]
  }

  private func assertNothingResolves(
    _ message: String, file: StaticString = #filePath, line: UInt = #line
  ) {
    let offenders = resolved().filter { $0.path != nil }.map { "\($0.name)=\($0.path ?? "")" }
    XCTAssertTrue(offenders.isEmpty, "\(message): \(offenders)", file: file, line: line)
  }

  private func assertEverythingResolves(
    under root: URL, file: StaticString = #filePath, line: UInt = #line
  ) {
    let want = expected(under: root)
    for (name, path) in resolved() {
      XCTAssertEqual(
        path, want[name], "\(name) が root（\(root.path)）配下へ解決していない", file: file, line: line)
    }
  }
}
