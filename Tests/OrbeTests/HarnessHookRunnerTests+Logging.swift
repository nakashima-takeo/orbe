import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

final class HookLogRecorder: @unchecked Sendable {
  private let lock = NSLock()
  private var stored: [HarnessHookRunner.LogEntry] = []

  var entries: [HarnessHookRunner.LogEntry] { lock.withLock { stored } }

  func append(_ entry: HarnessHookRunner.LogEntry) {
    lock.withLock { stored.append(entry) }
  }
}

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
      logs.entries,
      [
        .ended(event: .permissionRequest, command: "fail", ending: .exited(3)),
        .ended(event: .permissionRequest, command: "slow", ending: .limited(.elapsed)),
        .ended(event: .permissionRequest, command: "long", ending: .limited(.output)),
        .malformedOutput(event: .permissionRequest),
        .denied(event: .permissionRequest, reason: "rm -rf"),
        .notFoundInPATH(event: .stop, command: "orbe-missing-hook"),
      ])
  }
}
