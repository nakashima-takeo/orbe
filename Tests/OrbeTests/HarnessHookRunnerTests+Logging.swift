import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// フックのアプリログの受け口。どのスレッドからでも書ける。
final class HookLogRecorder: @unchecked Sendable {
  private let lock = NSLock()
  private var stored: [String] = []

  var lines: [String] { lock.withLock { stored } }

  func append(_ line: String) {
    lock.withLock { stored.append(line) }
  }
}

/// 裸コマンドの未検出・非ゼロ終了・時間切れ・出力上限超過・不正出力・`deny` の理由をアプリログへ 1 行ずつ残すことを守る。
///
/// 壊れると何が起きるか。フックが動かない理由や拒否した理由を、利用者が調べる手段が無くなる。
extension HarnessHookRunnerTests {
  func testFailuresMalformedOutputAndDenyReasonAreLogged() throws {
    let logs = HookLogRecorder()
    var limits = HarnessHookRunner.Limits.standard
    limits.maxStdoutBytes = 128
    let runner = HarnessHookRunner(
      limits: limits, pathProvider: { "/usr/bin:/bin" }, logSink: { logs.append($0) })
    limits.permissionTimeout = 0.3
    let shortRunner = HarnessHookRunner(
      limits: limits, pathProvider: { "/usr/bin:/bin" }, logSink: { logs.append($0) })

    _ = try evaluate([hook("fail", "exit 3")], runner: runner)
    _ = try evaluate([hook("slow", "sleep 60")], runner: shortRunner)
    _ = try evaluate([hook("long", "printf '%200s' ''")], runner: runner)
    _ = try evaluate([hook("bad", "echo 'allow'")], runner: runner)
    let deny = #"printf '%s' '{"decision": "deny", "reason": "rm\u001b[31m -rf"}'"#
    _ = try evaluate([hook("deny", deny)], runner: runner)
    runner.emit(
      .stop, context: context,
      source: .fixed([
        HarnessExtensionRuntimeHook(
          event: .stop, source: .user, plugin: nil, pluginRootPath: root.path,
          command: .bareCommand("orbe-missing-hook"), args: [])
      ]))
    pumpMain(until: { !runner.hasActiveRuns }, timeout: Support.timeout, "解決が終わる")

    XCTAssertEqual(
      logs.lines,
      [
        #"[harness-hook] PermissionRequest: command "fail" exited with status 3"#,
        #"[harness-hook] PermissionRequest: command "slow" timed out"#,
        #"[harness-hook] PermissionRequest: command "long" exceeded the output limit"#,
        "[harness-hook] PermissionRequest: ignored malformed output",
        "[harness-hook] PermissionRequest: denied: rm -rf",
        #"[harness-hook] Stop: command "orbe-missing-hook" not found in PATH"#,
      ])
  }
}
