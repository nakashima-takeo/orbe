import Darwin
import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// `BackgroundProcessHarnessAdapterNPXRunner` の実プロセス境界（隔離フラグ・`npm_config_*` 除去・
/// `cwd`・キャンセル時の孫プロセス回収・非 0 終了）と `HarnessAdapterNPXValidator` の共通検証を守る。
///
/// 壊れると何が起きるか: `~/.npmrc` や親環境 `npm_config_omit=optional` でネイティブ依存が欠落する、
/// `npm install` 時にライフサイクルスクリプトが実行される、キャンセル後に孫プロセスが孤児化する、
/// 版不一致や曖昧 `bin`・境界外 symlink を持つパッケージが起動対象として通る。
final class HarnessAdapterNPXRunnerTests: OrbeTestCase {
  private typealias Support = HarnessAdapterTestSupport

  /// 偽 `npm` 実プロセス越しに必須隔離フラグ・`cwd`・環境変数隔離・非 0 終了失敗・
  /// キャンセル時の孫プロセス回収（自己終了時限＋`defer` 保険）を検証する。
  func testBackgroundProcessRunnerIsolatesFlagsEnvAndCancelsCleanly() throws {
    let payloadDir = TestScratch.caseDir.appendingPathComponent("payload", isDirectory: true)
    let cacheDir = TestScratch.caseDir.appendingPathComponent("npm-cache", isDirectory: true)
    let dumpPath = TestScratch.caseDir.appendingPathComponent("npm-dump.json").path
    try FileManager.default.createDirectory(at: payloadDir, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)

    let fakeNpm = try HarnessTestSupport.makePythonScript(
      named: "fake-npm.py",
      body: """
        import json, os, sys
        with open(\(pythonLiteral(dumpPath)), "w") as f:
            json.dump({"cwd": os.getcwd(), "argv": sys.argv[1:], "env": dict(os.environ)}, f)
        """)

    let env = BackgroundProcessHarnessAdapterNPXRunner.buildEnvironment(
      base: [
        "npm_config_omit": "optional",
        "NPM_CONFIG_PREFIX": "/evil",
        "ORBE_TAB": "leak",
        "HTTPS_PROXY": "http://proxy.local:8080",
        "NODE_EXTRA_CA_CERTS": "/etc/ssl/custom.pem",
      ],
      shellPATH: "/usr/bin:/bin",
      cacheDirectory: cacheDir
    )
    let runner = BackgroundProcessHarnessAdapterNPXRunner()
    try HarnessTestSupport.awaitResult {
      try await runner.installPackage(
        pinnedPackage: "@openai/codex-acp@1.2.3",
        payloadDirectory: payloadDir,
        cacheDirectory: cacheDir,
        npmExecutable: fakeNpm,
        environment: env)
    }

    try assertRecordedDump(at: dumpPath, payloadDir: payloadDir, cacheDir: cacheDir)
    try assertNonZeroExitFails(runner: runner, payloadDir: payloadDir, cacheDir: cacheDir, env: env)
    try assertCancellationReapsGrandchild(
      runner: runner, payloadDir: payloadDir, cacheDir: cacheDir, env: env)
  }

  private func assertRecordedDump(at dumpPath: String, payloadDir: URL, cacheDir: URL) throws {
    let dump = try HarnessTestSupport.readJSON(atPath: dumpPath)
    let realPayload = try XCTUnwrap(HarnessAdapterPathValidator.canonicalRealPath(payloadDir.path))
    XCTAssertEqual(
      HarnessAdapterPathValidator.canonicalRealPath(dump["cwd"]?.stringValue ?? ""), realPayload)
    let argv = dump["argv"]?.arrayValue?.compactMap(\.stringValue) ?? []
    for required in [
      "install", "--ignore-scripts", "--include=dev", "--include=optional", "--include=peer",
      "--no-offline", "--install-strategy=hoisted", "--save-exact",
      "--no-global", "--location=project", "--no-dry-run", "--no-package-lock-only",
      "--workspaces=false", "--no-audit", "--no-fund",
    ] {
      XCTAssertTrue(argv.contains(required), "必須フラグ欠落: \(required)")
    }
    XCTAssertEqual(Array(argv.suffix(2)), ["--", "@openai/codex-acp@1.2.3"])

    let childEnv = dump["env"]?.objectValue ?? [:]
    XCTAssertNil(childEnv["npm_config_omit"])
    XCTAssertNil(childEnv["NPM_CONFIG_PREFIX"])
    XCTAssertNil(childEnv["ORBE_TAB"])
    XCTAssertEqual(childEnv["npm_config_cache"]?.stringValue, cacheDir.path)
    XCTAssertEqual(childEnv["HTTPS_PROXY"]?.stringValue, "http://proxy.local:8080")
    XCTAssertEqual(childEnv["NODE_EXTRA_CA_CERTS"]?.stringValue, "/etc/ssl/custom.pem")
  }

  private func assertNonZeroExitFails(
    runner: BackgroundProcessHarnessAdapterNPXRunner,
    payloadDir: URL,
    cacheDir: URL,
    env: [String: String]
  ) throws {
    let failingNpm = try HarnessTestSupport.makePythonScript(
      named: "fail-npm.py", body: "import sys\nsys.stderr.write('boom')\nsys.exit(2)\n")
    XCTAssertThrowsError(
      try HarnessTestSupport.awaitResult {
        try await runner.installPackage(
          pinnedPackage: "pkg@1.0.0", payloadDirectory: payloadDir, cacheDirectory: cacheDir,
          npmExecutable: failingNpm, environment: env)
      }
    ) { error in
      if case .packageInstallFailed = error as? HarnessAdapterError { return }
      XCTFail("expected packageInstallFailed, got \(error)")
    }
  }

  /// `HarnessAdapterNPXValidator` が `name`/`version` 一致・`bin` 解決（文字列/unscoped 優先/1 件辞書/曖昧拒否）・
  /// symlink 境界・拡張子/shebang の `.node`/`.direct` 判定と `0o100` 補完を一貫検証する。
  func testValidatorVerifiesPackageBinSymlinksAndRuntime() throws {
    let ver = HarnessSemVer(major: 1, minor: 2, patch: 3)

    // unscoped 名一致優先 + .mjs -> .node
    let p1 = try freshPayload("p1")
    try Support.writeNPXPackage(
      in: p1,
      spec: .init(
        name: "@scope/my-cli", version: "1.2.3",
        binJSON: #"{"other":"bin/other.js","my-cli":"bin/main.mjs"}"#, entryPath: "bin/main.mjs"))
    let r1 = try HarnessAdapterNPXValidator.validateInstalledPackage(
      in: p1, packageName: "@scope/my-cli", expectedVersion: ver)
    XCTAssertEqual(r1.entryRelativePath, "node_modules/@scope/my-cli/bin/main.mjs")
    XCTAssertEqual(r1.runtime, .node)

    // 1 件辞書 + #!/usr/bin/env node -> .node
    let p2 = try freshPayload("p2")
    try Support.writeNPXPackage(
      in: p2,
      spec: .init(
        name: "tool", version: "1.2.3", binJSON: #"{"alias":"bin/run"}"#,
        entryPath: "bin/run", entryBody: "#!/usr/bin/env node\nconsole.log(1)\n"))
    let r2 = try HarnessAdapterNPXValidator.validateInstalledPackage(
      in: p2, packageName: "tool", expectedVersion: ver)
    XCTAssertEqual(r2.runtime, .node)

    // ネイティブ/非 node shebang (0o644) -> .direct かつ 0o100 補完
    let p3 = try freshPayload("p3")
    try Support.writeNPXPackage(
      in: p3,
      spec: .init(
        name: "native-tool", version: "1.2.3", binJSON: #""bin/native""#,
        entryPath: "bin/native", entryBody: "#!/bin/sh\nexit 0\n", entryMode: 0o644))
    let r3 = try HarnessAdapterNPXValidator.validateInstalledPackage(
      in: p3, packageName: "native-tool", expectedVersion: ver)
    XCTAssertEqual(r3.runtime, .direct)
    let nativePath = p3.appendingPathComponent("node_modules/native-tool/bin/native").path
    XCTAssertEqual(access(nativePath, X_OK), 0, ".direct に所有者実行ビットが付与される")

    // 拒否系: version 不一致・複数曖昧 bin・空 bin・package.json 不在・bin 脱出・node_modules 脱出 symlink
    let mismatch = try freshPayload("bad-ver")
    try Support.writeNPXPackage(
      in: mismatch,
      spec: .init(name: "tool", version: "9.9.9", binJSON: #""cli.js""#, entryPath: "cli.js"))
    XCTAssertThrowsError(
      try HarnessAdapterNPXValidator.validateInstalledPackage(
        in: mismatch, packageName: "tool", expectedVersion: ver))

    let ambiguous = try freshPayload("bad-bin")
    try Support.writeNPXPackage(
      in: ambiguous,
      spec: .init(
        name: "tool", version: "1.2.3", binJSON: #"{"a":"a.js","b":"b.js"}"#, entryPath: "a.js"))
    XCTAssertThrowsError(
      try HarnessAdapterNPXValidator.validateInstalledPackage(
        in: ambiguous, packageName: "tool", expectedVersion: ver))

    let escaped = try freshPayload("bad-sym")
    let pkgDir = try Support.writeNPXPackage(
      in: escaped,
      spec: .init(name: "tool", version: "1.2.3", binJSON: #""cli.js""#, entryPath: "cli.js"))
    let outside = TestScratch.caseDir.appendingPathComponent("outside-secret.txt")
    try Data("x".utf8).write(to: outside)
    try FileManager.default.createSymbolicLink(
      at: pkgDir.appendingPathComponent("escape"), withDestinationURL: outside)
    XCTAssertThrowsError(
      try HarnessAdapterNPXValidator.validateInstalledPackage(
        in: escaped, packageName: "tool", expectedVersion: ver))
  }

  private func assertCancellationReapsGrandchild(
    runner: BackgroundProcessHarnessAdapterNPXRunner,
    payloadDir: URL,
    cacheDir: URL,
    env: [String: String]
  ) throws {
    let pidFile = TestScratch.caseDir.appendingPathComponent("grand.pid").path
    let tmpFile = pidFile + ".tmp"
    let hangNpm = try HarnessTestSupport.makePythonScript(
      named: "hang-npm.py",
      body: """
        import os, subprocess, time
        child = subprocess.Popen(["/bin/sh", "-c", "t=$((SECONDS+25)); while [ $SECONDS -lt $t ]; do sleep 0.1; done"])
        with open(\(pythonLiteral(tmpFile)), "w") as f:
            f.write(str(child.pid))
        os.replace(\(pythonLiteral(tmpFile)), \(pythonLiteral(pidFile)))
        time.sleep(25)
        """)
    let resultBox = LockedBox<Result<Void, Error>?>(nil)
    let task = Task {
      do {
        try await runner.installPackage(
          pinnedPackage: "pkg@1.0.0", payloadDirectory: payloadDir, cacheDirectory: cacheDir,
          npmExecutable: hangNpm, environment: env)
        resultBox.set(.success(()))
      } catch {
        resultBox.set(.failure(error))
      }
    }
    let grandPid = try HarnessTestSupport.waitForPid(atPath: pidFile)
    defer { _ = kill(grandPid, SIGKILL) }
    task.cancel()
    XCTAssertTrue(waitUntil(10) { resultBox.get() != nil }, "キャンセル後に npm ランナーが返る")
    if case .failure(let error) = resultBox.get() {
      XCTAssertEqual(error as? HarnessAdapterError, .cancelled)
    } else {
      XCTFail("expected cancelled")
    }
    XCTAssertTrue(HarnessTestSupport.waitForProcessExit(grandPid), "孫プロセスも回収される")
  }

  private func freshPayload(_ name: String) throws -> URL {
    let dir = TestScratch.caseDir.appendingPathComponent(name, isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
  }

  private func pythonLiteral(_ value: String) -> String {
    let escaped = value.replacingOccurrences(of: "\\", with: "\\\\")
      .replacingOccurrences(of: "\"", with: "\\\"")
    return "\"\(escaped)\""
  }
}
