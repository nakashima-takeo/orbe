import Darwin
import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// ACP アダプタの 3 段階解決優先順・fail-closed・環境変数合成・動的設定評価・状態診断・永続読出と
/// `ORBE_STATE_DIR` 隔離境界を守る。
///
/// 壊れると何が起きるか: カスタム設定や管理導入物が無視されて別版が暗黙起動する、
/// 破損した導入物や構文不正設定が黙って PATH へ落ちる、`.codex` で MCP フィルタ除外が欠落する、
/// 会話中の設定変更が子セッションへ反映されない、または `ORBE_STATE_DIR` 隔離が外れる。
final class HarnessAdapterResolverTests: OrbeTestCase {
  private typealias Support = HarnessAdapterTestSupport

  /// 永続 `settings.json` 読出で不正構文の ACP アダプタコマンドキーだけが脱落し、他キーと正常値は保たれる。
  func testSettingsPersistenceDropsOnlyMalformedHarnessAdapterCommandKey() throws {
    let json = """
      {
        "version": 1,
        "values": {
          "harness-adapter-command-claude": "  ENV=1 my-claude-acp  ",
          "harness-adapter-command-codex": "unclosed 'quote",
          "harness-adapter-command-agy": "agy acp --verbose"
        }
      }
      """
    try Data(json.utf8).write(to: settingsFile())
    let loaded = SettingsPersistence.loadGlobal()
    XCTAssertEqual(loaded[SettingKeys.harnessAdapterCommandClaude], "ENV=1 my-claude-acp")
    XCTAssertNil(loaded[SettingKeys.harnessAdapterCommandCodex], "不正構文キーのみ脱落")
    XCTAssertEqual(loaded[SettingKeys.harnessAdapterCommandAgy], "agy acp --verbose")
  }

  /// カスタム（WS 上書き→global 継承）→管理導入（`binary`/`npx .node`/`npx .direct`）→`ShellPATH` の順で解決し、
  /// 未検出をキャッシュせず後続配置を検出する。`agy` はローカル `agy acp` と管理導入の両方を解決できる。
  func testResolutionPriorityAndAllThreeCLIDefaults() throws {
    let binDir = TestScratch.caseDir.appendingPathComponent("path-bin", isDirectory: true)
    try FileManager.default.createDirectory(at: binDir, withIntermediateDirectories: true)
    let adaptersDir = try harnessAdaptersFolder()
    let resolver = HarnessAdapterResolver(pathProvider: { binDir.path })
    let empty = EffectiveSettings(SettingsLayer())

    XCTAssertThrowsError(try resolver.resolveCommand(for: .agy, settings: empty)) { error in
      XCTAssertEqual(error as? HarnessAdapterError, .adapterNotInstalled(.agy))
    }

    let claudeBin = try Support.makeExecutable(in: binDir, name: "claude-agent-acp")
    let codexBin = try Support.makeExecutable(in: binDir, name: "codex-acp")
    let agyBin = try Support.makeExecutable(in: binDir, name: "agy")
    let nodeBin = try Support.makeExecutable(in: binDir, name: "node")

    let pathClaude = try resolver.resolveCommand(for: .claude, settings: empty)
    XCTAssertEqual(pathClaude.executable, claudeBin.path)
    XCTAssertEqual(pathClaude.arguments, [])
    let pathCodex = try resolver.resolveCommand(for: .codex, settings: empty)
    XCTAssertEqual(pathCodex.executable, codexBin.path)
    let pathAgy = try resolver.resolveCommand(for: .agy, settings: empty)
    XCTAssertEqual(pathAgy.executable, agyBin.path)
    XCTAssertEqual(pathAgy.arguments, ["acp"])

    try Support.seedManagedBinary(in: adaptersDir, seed: .init(kind: .agy, cmd: "bin/agy-acp"))
    try Support.seedManagedNPX(
      in: adaptersDir, seed: .init(kind: .codex, runtime: .node, args: ["--stdio"]))
    try Support.seedManagedNPX(
      in: adaptersDir,
      seed: .init(
        kind: .claude, packageName: "claude-acp", binRel: "bin/cli", runtime: .direct,
        mode: 0o755))

    let agyGen = try Support.currentGenerationDir(for: .agy, in: adaptersDir)
    let managedAgy = try resolver.resolveCommand(for: .agy, settings: empty)
    XCTAssertTrue(
      managedAgy.executable.hasSuffix(
        "/agy/versions/\(agyGen.lastPathComponent)/payload/bin/agy-acp")
    )
    let managedCodex = try resolver.resolveCommand(for: .codex, settings: empty)
    XCTAssertEqual(managedCodex.executable, nodeBin.path)
    XCTAssertEqual(managedCodex.arguments.count, 2)
    XCTAssertTrue(managedCodex.arguments[0].hasSuffix("/dist/index.js"))
    XCTAssertEqual(managedCodex.arguments[1], "--stdio")
    let managedClaude = try resolver.resolveCommand(for: .claude, settings: empty)
    XCTAssertTrue(managedClaude.executable.hasSuffix("/node_modules/claude-acp/bin/cli"))

    var global = SettingsLayer()
    global[SettingKeys.harnessAdapterCommandAgy] = "GLOBAL=1 agy-custom"
    var ws = SettingsLayer()
    ws[SettingKeys.harnessAdapterCommandAgy] = "  WS=1 agy-ws  "
    let fromGlobal = try resolver.resolveCommand(for: .agy, settings: EffectiveSettings(global))
    XCTAssertEqual(fromGlobal.executable, "/bin/sh")
    XCTAssertEqual(fromGlobal.arguments, ["-c", "--", "GLOBAL=1 agy-custom \"$@\"", "_"])
    let fromWS = try resolver.resolveCommand(
      for: .agy, settings: EffectiveSettings(global.overlaid(with: ws)))
    XCTAssertEqual(fromWS.arguments, ["-c", "--", "WS=1 agy-ws \"$@\"", "_"])
  }

  /// カスタム構文不正・管理導入先 symlink・破損マニフェスト・実行権限欠落・`node` 欠落は
  /// 下位段階（管理導入や `ShellPATH`）へ黙ってフォールバックせず明示エラーを返す。
  func testFailClosedDoesNotFallbackToLowerTier() throws {
    let binDir = TestScratch.caseDir.appendingPathComponent("path-bin", isDirectory: true)
    try Support.makeExecutable(in: binDir, name: "claude-agent-acp")
    try Support.makeExecutable(in: binDir, name: "codex-acp")
    let adaptersDir = try harnessAdaptersFolder()
    try FileManager.default.createDirectory(at: adaptersDir, withIntermediateDirectories: true)
    let resolver = HarnessAdapterResolver(pathProvider: { binDir.path })
    let empty = EffectiveSettings(SettingsLayer())

    try Support.seedManagedBinary(in: adaptersDir, seed: .init(kind: .claude))
    var badCustom = SettingsLayer()
    badCustom[SettingKeys.harnessAdapterCommandClaude] = "unclosed 'quote"
    assertError(try resolver.resolveCommand(for: .claude, settings: EffectiveSettings(badCustom))) {
      if case .invalidCustomCommand(.claude, _) = $0 { return true }
      return false
    }

    // 実行権限欠落 → PATH へ落とさない
    let claudeGen = try Support.currentGenerationDir(for: .claude, in: adaptersDir)
    let claudeTarget = claudeGen.appendingPathComponent("payload/bin/adapter")
    try FileManager.default.setAttributes(
      [.posixPermissions: 0o644], ofItemAtPath: claudeTarget.path)
    assertError(try resolver.resolveCommand(for: .claude, settings: empty)) {
      if case .corruptManagedAdapter(.claude, _) = $0 { return true }
      return false
    }

    // manifest.json が symlink → 拒否（直前の 0o644 状態を持ち越さないよう 0o755 へ戻す）
    try FileManager.default.setAttributes(
      [.posixPermissions: 0o755], ofItemAtPath: claudeTarget.path)
    _ = try resolver.resolveCommand(for: .claude, settings: empty)
    let realManifestDir = TestScratch.caseDir.appendingPathComponent(
      "ext-manifest", isDirectory: true)
    try FileManager.default.createDirectory(at: realManifestDir, withIntermediateDirectories: true)
    let realManifest = realManifestDir.appendingPathComponent("manifest.json")
    let manifestURL = claudeGen.appendingPathComponent("manifest.json")
    try FileManager.default.moveItem(at: manifestURL, to: realManifest)
    try FileManager.default.createSymbolicLink(at: manifestURL, withDestinationURL: realManifest)
    assertError(try resolver.resolveCommand(for: .claude, settings: empty)) {
      if case .corruptManagedAdapter(.claude, _) = $0 { return true }
      return false
    }

    // adapters/<kind> 自体が symlink → .unsafeManagedPath
    let externalDir = TestScratch.caseDir.appendingPathComponent("ext-agy/agy", isDirectory: true)
    try FileManager.default.createDirectory(at: externalDir, withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(
      at: adaptersDir.appendingPathComponent("agy"), withDestinationURL: externalDir)
    assertError(try resolver.resolveCommand(for: .agy, settings: empty)) {
      if case .unsafeManagedPath = $0 { return true }
      return false
    }

    // npx .node で node 未検出 → PATH の codex-acp へ落とさない
    try Support.seedManagedNPX(in: adaptersDir, seed: .init(kind: .codex, runtime: .node))
    XCTAssertThrowsError(try resolver.resolveCommand(for: .codex, settings: empty)) { error in
      XCTAssertEqual(error as? HarnessAdapterError, .missingNodeRuntime(.codex))
    }
  }

  /// 環境変数は Orbe/継承マーカーを除去したベースへ `manifest.env` を重ね、`PATH` と `.codex` の
  /// `DISABLE_MCP_CONFIG_FILTERING=true` を最後勝ちで確定する。`makeLauncher` は毎回最新設定を評価する。
  func testEnvironmentCompositionAndDynamicLauncher() throws {
    let binDir = TestScratch.caseDir.appendingPathComponent("path-bin", isDirectory: true)
    try Support.makeExecutable(in: binDir, name: "claude-agent-acp")
    let adaptersDir = try harnessAdaptersFolder()
    try Support.seedManagedBinary(
      in: adaptersDir,
      seed: .init(
        kind: .codex,
        env: ["CUSTOM_FLAG": "from-manifest", "DISABLE_MCP_CONFIG_FILTERING": "false"]))

    let baseEnv: [String: String] = [
      "KEEP_VAR": "kept",
      "ORBE_TAB": "leak",
      "ORBE_RUN_TOKEN": "secret",
      "CLAUDECODE": "1",
      "PATH": "/stale",
    ]
    let resolver = HarnessAdapterResolver(pathProvider: { binDir.path }, baseEnvironment: baseEnv)
    let codexCmd = try resolver.resolveCommand(for: .codex, settings: EffectiveSettings(.init()))
    let env = try XCTUnwrap(codexCmd.environment)
    XCTAssertEqual(env["KEEP_VAR"], "kept")
    XCTAssertEqual(env["CUSTOM_FLAG"], "from-manifest")
    XCTAssertEqual(env["PATH"], binDir.path)
    XCTAssertEqual(env["DISABLE_MCP_CONFIG_FILTERING"], "true", "codex 強制変数は最後勝ち")
    XCTAssertNil(env["ORBE_TAB"])
    XCTAssertNil(env["ORBE_RUN_TOKEN"])
    XCTAssertNil(env["CLAUDECODE"])

    let claudeCmd = try resolver.resolveCommand(for: .claude, settings: EffectiveSettings(.init()))
    XCTAssertNil(claudeCmd.environment?["DISABLE_MCP_CONFIG_FILTERING"])

    var current = SettingsLayer()
    let launcher = resolver.makeLauncher { EffectiveSettings(current) }
    XCTAssertTrue(try launcher(.claude).executable.hasSuffix("/claude-agent-acp"))
    current[SettingKeys.harnessAdapterCommandClaude] = "dynamic-claude --acp"
    let updated = try launcher(.claude)
    XCTAssertEqual(updated.executable, "/bin/sh")
    XCTAssertEqual(updated.arguments, ["-c", "--", "dynamic-claude --acp \"$@\"", "_"])
  }

  /// `inspect` はカスタム設定有効時でも管理導入・PATH・Node・更新判定（更新あり/最新/先行）を一貫して返す。
  func testInspectReportsCompleteStatusAndUpdateState() throws {
    let binDir = TestScratch.caseDir.appendingPathComponent("path-bin", isDirectory: true)
    let claudeBin = try Support.makeExecutable(in: binDir, name: "claude-agent-acp")
    let nodeBin = try Support.makeExecutable(in: binDir, name: "node")
    let adaptersDir = try harnessAdaptersFolder()
    let manifest = try Support.seedManagedBinary(
      in: adaptersDir, seed: .init(kind: .claude, version: "1.2.0"))
    let resolver = HarnessAdapterResolver(pathProvider: { binDir.path })

    var layer = SettingsLayer()
    layer[SettingKeys.harnessAdapterCommandClaude] = "  my-claude  "
    let snapshotNewer = makeSnapshot(version: "1.10.0")
    let status = resolver.inspect(
      for: .claude, settings: EffectiveSettings(layer), registry: snapshotNewer)
    XCTAssertTrue(status.isAvailable)
    XCTAssertEqual(status.activeSource, .custom(command: "my-claude"))
    XCTAssertEqual(status.managedState, .installed(manifest))
    XCTAssertEqual(status.detectedPath, claudeBin.path)
    XCTAssertEqual(status.nodeToolchain.node, nodeBin.path)
    XCTAssertEqual(
      status.updateState,
      .updateAvailable(
        installed: HarnessSemVer(major: 1, minor: 2, patch: 0),
        latest: HarnessSemVer(major: 1, minor: 10, patch: 0)))

    let same = resolver.inspect(
      for: .claude, settings: EffectiveSettings(.init()), registry: makeSnapshot(version: "1.2.0"))
    XCTAssertEqual(
      same.updateState, .upToDate(version: HarnessSemVer(major: 1, minor: 2, patch: 0)))
    let older = resolver.inspect(
      for: .claude, settings: EffectiveSettings(.init()), registry: makeSnapshot(version: "1.1.9"))
    XCTAssertEqual(
      older.updateState,
      .aheadOfRegistry(
        installed: HarnessSemVer(major: 1, minor: 2, patch: 0),
        latest: HarnessSemVer(major: 1, minor: 1, patch: 9)))
  }

  /// `folderOverride == nil` の本番経路は `ORBE_STATE_DIR/harness/adapters` を指し親 `harness` の symlink を拒否する。
  /// DI 注入経路では親が symlink（`/tmp -> /private/tmp` 相当）でも誤拒否しない。
  func testDefaultStateDirIsolationAndParentHarnessSymlinkBoundary() throws {
    let savedOverride = HarnessAdapterPersistence.folderOverride
    let savedStateDir = getenv("ORBE_STATE_DIR").map { String(cString: $0) }
    defer {
      HarnessAdapterPersistence.folderOverride = savedOverride
      if let savedStateDir {
        setenv("ORBE_STATE_DIR", savedStateDir, 1)
      } else {
        unsetenv("ORBE_STATE_DIR")
      }
    }

    let stateRoot = TestScratch.caseDir.appendingPathComponent("custom-state", isDirectory: true)
    let realHarness = TestScratch.caseDir.appendingPathComponent(
      "real-harness/harness", isDirectory: true)
    try FileManager.default.createDirectory(at: stateRoot, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: realHarness, withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(
      at: stateRoot.appendingPathComponent("harness"), withDestinationURL: realHarness)

    HarnessAdapterPersistence.folderOverride = nil
    setenv("ORBE_STATE_DIR", stateRoot.path, 1)
    let defaultRoot = try XCTUnwrap(HarnessAdapterPersistence.resolveRootLocation())
    XCTAssertEqual(
      defaultRoot.url.path, stateRoot.appendingPathComponent("harness/adapters").path)
    XCTAssertThrowsError(
      try HarnessAdapterPersistence.createStagingJob(for: .claude, in: defaultRoot)
    ) { error in
      if case .unsafeManagedPath = error as? HarnessAdapterError { return }
      XCTFail("expected unsafeManagedPath, got \(error)")
    }

    let injectedRoot = try XCTUnwrap(
      HarnessAdapterPersistence.resolveRootLocation {
        stateRoot.appendingPathComponent("harness/adapters", isDirectory: true)
      })
    let job = try HarnessAdapterPersistence.createStagingJob(for: .claude, in: injectedRoot)
    HarnessAdapterPersistence.removeStagingJob(job, in: injectedRoot)
  }

  private func makeSnapshot(version: String) -> HarnessRegistrySnapshot {
    let entry = Support.makeBinaryEntry(
      kind: .claude, version: version, sha256: String(repeating: "a", count: 64))
    return HarnessRegistrySnapshot(
      schemaVersion: "1.0.0", fetchedAt: Date(timeIntervalSince1970: 0),
      entries: [.claude: .success(entry)])
  }

  private func assertError<T>(
    _ expression: @autoclosure () throws -> T,
    file: StaticString = #filePath,
    line: UInt = #line,
    matches: (HarnessAdapterError) -> Bool
  ) {
    XCTAssertThrowsError(try expression(), file: file, line: line) { error in
      guard let adapterError = error as? HarnessAdapterError, matches(adapterError) else {
        XCTFail("予期しないエラー: \(error)", file: file, line: line)
        return
      }
    }
  }
}
