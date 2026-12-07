import Darwin
import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// `BackgroundProcessHarnessAdapterNPXRunner` の実プロセス境界（隔離フラグ・`npm_config_*` 除去・
/// 推移的依存遮断・タイムアウト設定・`stderr` 末尾抽出・キャンセル統一と孫プロセス回収）と
/// `HarnessAdapterNPXValidator` の共通検証・shebang 判定を守る。
///
/// 壊れると何が起きるか: `~/.npmrc` や親環境 `npm_config_*` で依存欠落や推移的 Git 実行が起きる、
/// 失敗時の `stderr` 末尾原因行が欠落する、キャンセル後に孫プロセスが孤児化する、
/// 版/名前不一致・`node_modules` 境界外 symlink・誤 shebang 判定のパッケージが起動対象に通る。
final class HarnessAdapterNPXRunnerTests: OrbeTestCase {
  typealias Support = HarnessAdapterTestSupport

  /// 偽 `npm` 実プロセス越しに必須隔離フラグ・`cwd`・環境変数隔離/依存遮断・非 0 終了の末尾 `stderr`・
  /// 事前キャンセル例外統一・実行中キャンセル時の孫プロセス回収を検証する。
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
        "PATH": "/stale",
        "npm_config_omit": "optional",
        "NPM_CONFIG_PREFIX": "/evil",
        "NPM_CONFIG_LOGS_MAX": "10",
        "npm_config_allow_git": "all",
        "ORBE_TAB": "leak",
        "HTTPS_PROXY": "http://proxy.local:8080",
        "NODE_EXTRA_CA_CERTS": "/etc/ssl/custom.pem",
      ],
      shellPATH: "/usr/bin:/bin",
      cacheDirectory: cacheDir
    )
    let runner = BackgroundProcessHarnessAdapterNPXRunner()
    XCTAssertEqual(BackgroundProcessHarnessAdapterNPXRunner.elapsedLimit, 600)
    XCTAssertNil(
      BackgroundProcessHarnessAdapterNPXRunner.idleLimit,
      "非 TTY npm は無出力のため idle 打切りを置かない")

    try HarnessTestSupport.awaitResult {
      try await runner.installPackage(
        pinnedPackage: "@openai/codex-acp@1.2.3",
        payloadDirectory: payloadDir, cacheDirectory: cacheDir,
        npmExecutable: fakeNpm, environment: env)
    }

    try assertRecordedDump(at: dumpPath, payloadDir: payloadDir, cacheDir: cacheDir)
    try assertNonZeroExitExtractsStderrTail(
      runner: runner, payloadDir: payloadDir, cacheDir: cacheDir, env: env)
    try assertPreCancelledThrowsAdapterCancelled(
      runner: runner, payloadDir: payloadDir, cacheDir: cacheDir, env: env)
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
    XCTAssertEqual(childEnv["PATH"]?.stringValue, "/usr/bin:/bin")
    XCTAssertNil(childEnv["npm_config_omit"])
    XCTAssertNil(childEnv["NPM_CONFIG_PREFIX"])
    XCTAssertNil(childEnv["ORBE_TAB"])
    XCTAssertEqual(childEnv["npm_config_cache"]?.stringValue, cacheDir.path)
    XCTAssertEqual(childEnv["npm_config_color"]?.stringValue, "false")
    XCTAssertEqual(childEnv["npm_config_logs_max"]?.stringValue, "0")
    XCTAssertEqual(childEnv["npm_config_fetch_timeout"]?.stringValue, "600000")
    XCTAssertEqual(childEnv["npm_config_allow_git"]?.stringValue, "none")
    XCTAssertEqual(childEnv["npm_config_allow_remote"]?.stringValue, "none")
    XCTAssertEqual(childEnv["npm_config_allow_file"]?.stringValue, "none")
    XCTAssertEqual(childEnv["npm_config_allow_directory"]?.stringValue, "none")
    XCTAssertEqual(childEnv["npm_config_git"]?.stringValue, "/usr/bin/false")
    XCTAssertEqual(childEnv["npm_config_script_shell"]?.stringValue, "/usr/bin/false")
    XCTAssertEqual(childEnv["HTTPS_PROXY"]?.stringValue, "http://proxy.local:8080")
    XCTAssertEqual(childEnv["NODE_EXTRA_CA_CERTS"]?.stringValue, "/etc/ssl/custom.pem")
  }

  private func assertNonZeroExitExtractsStderrTail(
    runner: BackgroundProcessHarnessAdapterNPXRunner,
    payloadDir: URL, cacheDir: URL, env: [String: String]
  ) throws {
    // 64 KiB 超の stderr でも末尾保持で原因行を抽出し、ANSI 残骸（[31m/[0m）・Bidi を除去する。
    let failingNpm = try HarnessTestSupport.makePythonScript(
      named: "fail-npm.py",
      body: """
        import sys
        sys.stderr.write("HEAD_WARN_000 " + ("w" * 70000) + "\\nnpm error code ENOTCACHED\\n")
        sys.stderr.write("\\x1b[31m\\u202eTAIL_MARKER_E404\\x1b[0m\\n")
        sys.exit(2)
        """)
    XCTAssertThrowsError(
      try HarnessTestSupport.awaitResult {
        try await runner.installPackage(
          pinnedPackage: "pkg@1.0.0", payloadDirectory: payloadDir, cacheDirectory: cacheDir,
          npmExecutable: failingNpm, environment: env)
      }
    ) { error in
      guard case .packageInstallFailed(let detail) = error as? HarnessAdapterError else {
        return XCTFail("expected packageInstallFailed, got \(error)")
      }
      XCTAssertTrue(detail.hasSuffix("TAIL_MARKER_E404"), "末尾エラー行が残る: \(detail)")
      XCTAssertFalse(detail.contains("HEAD_WARN_000"), "先頭警告は切り捨てられる: \(detail)")
      XCTAssertFalse(detail.contains("\u{001B}"), "ANSI ESC が除去される")
      XCTAssertFalse(detail.contains("[31m"), "ANSI CSI パラメータが残留しない: \(detail)")
      XCTAssertFalse(detail.contains("[0m"), "ANSI リセットシーケンスが残留しない: \(detail)")
      XCTAssertFalse(detail.contains("\u{202E}"), "Bidi が除去される")
      XCTAssertFalse(detail.contains("11.18.0"), "通常失敗には EALLOWREMOTE 案内を付けない")
      XCTAssertFalse(detail.contains("カスタムコマンド"), "通常失敗には代替案内を付けない")
    }

    try assertAllowRemoteHintAndStderrTailBoundaries(
      runner: runner, payloadDir: payloadDir, cacheDir: cacheDir, env: env)
  }

  private func assertAllowRemoteHintAndStderrTailBoundaries(
    runner: BackgroundProcessHarnessAdapterNPXRunner,
    payloadDir: URL, cacheDir: URL, env: [String: String]
  ) throws {
    // EALLOWREMOTE の後に 4 KiB 超（かつ 64 KiB 未満）のログが続き detail（末尾 300 スカラ）から
    // 押し出されていても、切り詰め前 stderr から判定して npm 11.18.0 以上・代替案内を付与する。
    let allowRemoteNpm = try HarnessTestSupport.makePythonScript(
      named: "allow-remote-npm.py",
      body: """
        import sys
        sys.stderr.write("npm error code EALLOWREMOTE\\n")
        sys.stderr.write("npm error Refusing to fetch pkg\\n")
        sys.stderr.write("npm error " + ("x" * 4500) + "\\n")
        sys.stderr.write("npm error A complete log of this run can be found in: /cache/_logs/debug-0.log\\n")
        sys.exit(1)
        """)
    XCTAssertThrowsError(
      try HarnessTestSupport.awaitResult {
        try await runner.installPackage(
          pinnedPackage: "pkg@1.0.0", payloadDirectory: payloadDir, cacheDirectory: cacheDir,
          npmExecutable: allowRemoteNpm, environment: env)
      }
    ) { error in
      guard let adapterError = error as? HarnessAdapterError,
        case .packageInstallFailed(let detail) = adapterError
      else {
        return XCTFail("expected packageInstallFailed, got \(error)")
      }
      XCTAssertFalse(detail.contains("EALLOWREMOTE"), "detail から押し出されている前提: \(detail)")
      XCTAssertTrue(detail.contains("debug-0.log"), detail)
      XCTAssertTrue(detail.contains("npm 11.18.0"), "EALLOWREMOTE 時は更新案内を補足: \(detail)")
      XCTAssertTrue(detail.contains("カスタムコマンド設定または手動導入"), detail)
      XCTAssertTrue(
        adapterError.errorDescription?.contains("npm 11.18.0") == true,
        "errorDescription 上限（500 スカラ）で案内が欠落しない")
    }

    // 4 KiB 境界が 4B 文字（F0 9F 98 80）の継続バイト 0x9F に当たり、
    // 空白畳み込み後も末尾 300 スカラ内に残る入力で U+FFFD 非混入を検証する。
    let multiByte =
      Data("😀".utf8) + Data(repeating: 0x20, count: 4_087) + Data("END_MB".utf8)
    XCTAssertEqual(multiByte.count, 4_097)
    XCTAssertEqual(multiByte.suffix(4_096).first, 0x9F)
    let formatted = BackgroundProcessHarnessAdapterNPXRunner.formatStderrTail(multiByte)
    XCTAssertEqual(formatted, "END_MB")
    XCTAssertFalse(formatted.contains("\u{FFFD}"))

    // 4 KiB 未満かつ 300 スカラ超のマルチバイト入力で末尾 300 スカラ上限切り詰めを検証する。
    let overScalarLimit = Data((String(repeating: "😀", count: 350) + " END_MB").utf8)
    XCTAssertEqual(overScalarLimit.count, 1_407)
    let truncated = BackgroundProcessHarnessAdapterNPXRunner.formatStderrTail(overScalarLimit)
    XCTAssertEqual(truncated.unicodeScalars.count, 300)
    XCTAssertEqual(truncated, String(repeating: "😀", count: 293) + " END_MB")
  }

  private func assertPreCancelledThrowsAdapterCancelled(
    runner: BackgroundProcessHarnessAdapterNPXRunner,
    payloadDir: URL, cacheDir: URL, env: [String: String]
  ) throws {
    let markerPath = TestScratch.caseDir.appendingPathComponent("should-not-run").path
    let markerNpm = try HarnessTestSupport.makePythonScript(
      named: "marker-npm.py",
      body: "open(\(pythonLiteral(markerPath)), 'w').write('ran')\n")
    let gate = AsyncGate()
    let box = LockedBox<Result<Void, Error>?>(nil)
    let task = Task {
      _ = await gate.wait(resumeOnCancel: true)
      do {
        try await runner.installPackage(
          pinnedPackage: "pkg@1.0.0", payloadDirectory: payloadDir, cacheDirectory: cacheDir,
          npmExecutable: markerNpm, environment: env)
        box.set(.success(()))
      } catch {
        box.set(.failure(error))
      }
    }
    pumpMain(until: { gate.hasEntered }, "タスク開始待ち")
    task.cancel()
    pumpMain(until: { box.get() != nil }, "事前キャンセル後に即復帰")
    if case .failure(let error) = box.get() {
      XCTAssertEqual(error as? HarnessAdapterError, .cancelled)
    } else {
      XCTFail("expected HarnessAdapterError.cancelled, got \(String(describing: box.get()))")
    }
    XCTAssertFalse(FileManager.default.fileExists(atPath: markerPath))
  }

  private func assertCancellationReapsGrandchild(
    runner: BackgroundProcessHarnessAdapterNPXRunner,
    payloadDir: URL, cacheDir: URL, env: [String: String]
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

  func freshPayload(_ name: String) throws -> URL {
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
