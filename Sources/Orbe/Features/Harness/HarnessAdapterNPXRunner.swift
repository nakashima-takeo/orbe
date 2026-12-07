import Darwin
import Foundation

/// `npm install` の外部起動のみを担う純 I/O プロトコル。
/// 導入後の `package.json` 版一致・`bin` 解決・symlink 検査・ランタイム判定は `HarnessAdapterNPXValidator` で実行する。
protocol HarnessAdapterNPXRunner: Sendable {
  func installPackage(
    pinnedPackage: String,
    payloadDirectory: URL,
    cacheDirectory: URL,
    npmExecutable: String,
    environment: [String: String]
  ) async throws
}

/// テスト隔離用の `npx` 導入ランナー生成点。
enum HarnessAdapterNPXRunnerFactory {
  nonisolated(unsafe) static var makeOverride: (() -> any HarnessAdapterNPXRunner)?

  static func make() -> any HarnessAdapterNPXRunner {
    makeOverride?() ?? BackgroundProcessHarnessAdapterNPXRunner()
  }
}

/// テスト環境で `npm` 起動と外部通信を遮断するランナー実装。
struct BlockedHarnessAdapterNPXRunner: HarnessAdapterNPXRunner {
  func installPackage(
    pinnedPackage: String,
    payloadDirectory: URL,
    cacheDirectory: URL,
    npmExecutable: String,
    environment: [String: String]
  ) async throws {
    throw HarnessAdapterError.networkBlockedInTest
  }
}

/// `BackgroundProcess` を用いて `--ignore-scripts` 固定版 `npm install` を実行する本番ランナー。
struct BackgroundProcessHarnessAdapterNPXRunner: HarnessAdapterNPXRunner {
  static let elapsedLimit: TimeInterval = 600
  static let idleLimit: TimeInterval? = nil
  static let captureLimit = 65_536
  private static let stderrTailBytes = 4_096
  private static let stderrTailScalarLimit = 300

  private final class ProcessBox: @unchecked Sendable {
    let process: BackgroundProcess
    init(_ process: BackgroundProcess) { self.process = process }
  }

  static func buildArguments(
    pinnedPackage: String,
    payloadDirectory: URL,
    cacheDirectory: URL
  ) -> [String] {
    [
      "install",
      "--prefix", payloadDirectory.path,
      "--cache", cacheDirectory.path,
      "--no-audit",
      "--no-fund",
      "--save-exact",
      "--ignore-scripts",
      "--include=dev",
      "--include=optional",
      "--include=peer",
      "--no-offline",
      "--install-strategy=hoisted",
      "--no-global",
      "--location=project",
      "--no-dry-run",
      "--no-package-lock-only",
      "--workspaces=false",
      "--",
      pinnedPackage,
    ]
  }

  /// 親環境の `npm_config_*`（大小非区別）を除去し、キャッシュ隔離・デバッグログ生成抑止
  /// （`npm_config_logs_max=0`）・タイムアウト・無色出力および `npm_config_git` /
  /// `npm_config_script_shell` を設定する。
  /// `npm_config_allow_{git,remote,file,directory}=none` は best-effort の多層防御であり、
  /// 通常レジストリは `npm >= 11.15.0`、`replace-registry-host` ミラー／プロキシは
  /// `npm >= 11.18.0` で全 4 変数が有効、`11.9.0..11.13.x` は `allow-git` のみ有効、
  /// それ以前の版（`10.9.x` 等）では未知変数として無視される。
  /// `npm 11.14.0` / `11.14.1` の Arborist 不具合で `EALLOWREMOTE` が発生し得るほか、
  /// `npm_config_allow_remote=none` の環境変数強制により `~/.npmrc` の `allow-remote` は
  /// 上書きできないため、メタデータと tarball のオリジン／パスが真に分離された
  /// プライベートレジストリは管理導入対象外（カスタムコマンド設定または `ShellPATH` 手動導入を利用）。
  static func buildEnvironment(
    base: [String: String]?,
    shellPATH: String,
    cacheDirectory: URL
  ) -> [String: String] {
    var env = HarnessProcess.sanitizedEnvironment(from: base)
    for key in env.keys where key.lowercased().hasPrefix("npm_config_") {
      env.removeValue(forKey: key)
    }
    env["PATH"] = shellPATH
    env["npm_config_cache"] = cacheDirectory.path
    env["npm_config_update_notifier"] = "false"
    env["npm_config_fund"] = "false"
    env["npm_config_audit"] = "false"
    env["npm_config_color"] = "false"
    env["npm_config_logs_max"] = "0"
    env["npm_config_fetch_timeout"] = "600000"
    env["npm_config_allow_git"] = "none"
    env["npm_config_allow_remote"] = "none"
    env["npm_config_allow_file"] = "none"
    env["npm_config_allow_directory"] = "none"
    env["npm_config_git"] = "/usr/bin/false"
    env["npm_config_script_shell"] = "/usr/bin/false"
    return env
  }

  func installPackage(
    pinnedPackage: String,
    payloadDirectory: URL,
    cacheDirectory: URL,
    npmExecutable: String,
    environment: [String: String]
  ) async throws {
    if Task.isCancelled { throw HarnessAdapterError.cancelled }
    let spec = BackgroundProcess.Spec(
      executable: npmExecutable,
      arguments: Self.buildArguments(
        pinnedPackage: pinnedPackage,
        payloadDirectory: payloadDirectory,
        cacheDirectory: cacheDirectory
      ),
      environment: environment,
      directory: payloadDirectory.path,
      stdin: nil,
      elapsedLimit: Self.elapsedLimit,
      idleLimit: Self.idleLimit,
      stdout: .collect(.init(limit: Self.captureLimit, overflowStops: false)),
      stderr: .init(limit: Self.captureLimit, overflowStops: false, retention: .tail)
    )
    let box = ProcessBox(BackgroundProcess(spec))
    let outcome = await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        DispatchQueue.global(qos: .userInitiated).async {
          continuation.resume(returning: box.process.run())
        }
      }
    } onCancel: {
      box.process.stop()
    }

    if Task.isCancelled { throw HarnessAdapterError.cancelled }
    switch outcome.ending {
    case .exited(0):
      return
    case .stopped:
      throw HarnessAdapterError.cancelled
    case .exited(let code):
      let detail = Self.formatStderrTail(outcome.stderr.data)
      let suffix = detail.isEmpty ? "" : ": \(detail)"
      let hint =
        Self.containsAllowRemoteError(outcome.stderr.data)
        ? "（npm 11.18.0 以上へ更新するか、分離型プライベートレジストリではカスタムコマンド設定または手動導入を利用してください）"
        : ""
      throw HarnessAdapterError.packageInstallFailed(
        "npm install が終了コード \(code) で失敗しました\(suffix)\(hint)")
    case .signaled(let sig):
      throw HarnessAdapterError.packageInstallFailed("npm install がシグナル \(sig) で終了しました")
    case .limited(let limit):
      throw HarnessAdapterError.packageInstallFailed("npm install が上限（\(limit)）に達しました")
    case .launchFailed(let code):
      throw HarnessAdapterError.packageInstallFailed(
        "npm の起動に失敗しました（\(String(cString: strerror(code)))）")
    }
  }

  static func formatStderrTail(_ data: Data) -> String {
    let sanitized = decodeAndSanitizeStderr(data.suffix(stderrTailBytes))
    var collapsed = String.UnicodeScalarView()
    var pendingSpace = false
    for scalar in sanitized.unicodeScalars {
      if CharacterSet.whitespacesAndNewlines.contains(scalar) {
        if !collapsed.isEmpty { pendingSpace = true }
        continue
      }
      if pendingSpace {
        collapsed.append(" ")
        pendingSpace = false
      }
      collapsed.append(scalar)
    }
    let tail = collapsed.suffix(stderrTailScalarLimit)
    let trimmed = tail.drop { $0 == " " }
    return String(trimmed)
  }

  private static func decodeAndSanitizeStderr(_ data: Data) -> String {
    HarnessTextSanitizer.sanitizeOutput(HarnessProcess.decodeUTF8Tail(data))
  }

  private static func containsAllowRemoteError(_ data: Data) -> Bool {
    decodeAndSanitizeStderr(data).range(of: "EALLOWREMOTE", options: .literal) != nil
  }
}
