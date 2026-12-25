import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// `PermissionRequest` の合成（`deny` 優先・`allow` は後続の `deny` が無いことを確かめて確定・取消時は先行の `allow` を捨てる）と、
/// 子プロセスの起動条件（標準入力・作業ディレクトリ・環境変数・`PATH` 解決）・取消と終了時の停止を守る。
///
/// 壊れると何が起きるか。後続のフックが拒否したツールが自動許可される。取り消した要求に古い `allow` が適用される。
/// 終了後もフックの子が残る。フックがパッケージ外の作業ディレクトリや Orbe 内部の環境変数を受け取る。
@MainActor
final class HarnessHookRunnerTests: OrbeTestCase {
  typealias Support = HarnessEngineTestSupport

  let context = HarnessHookSessionContext(
    conversationId: "C1", sessionId: "s1", cwd: "/tmp/work", kind: .claude, isRoot: true,
    role: nil)

  var root: URL { TestScratch.caseDir }

  func scratch(_ name: String) -> String {
    root.appendingPathComponent(name).path
  }

  func makeRunner(
    timeout: TimeInterval = 10, logs: HookLogRecorder = HookLogRecorder()
  ) -> HarnessHookRunner {
    var limits = HarnessHookRunner.Limits.standard
    limits.nonBlockingTimeout = timeout
    limits.permissionTimeout = timeout
    return HarnessHookRunner(
      limits: limits, pathProvider: { "/usr/bin:/bin" }, logSink: { logs.append($0) })
  }

  /// `body` を実行するハンドラ。
  func hook(
    _ name: String, _ body: String, event: HarnessHookEvent = .permissionRequest
  ) throws -> HarnessExtensionRuntimeHook {
    let url = root.appendingPathComponent("hooks/\(name)")
    try ExtensionCatalogFixture.executable(at: url, body)
    return HarnessExtensionRuntimeHook(
      event: event, source: .user, plugin: nil, pluginRootPath: root.path,
      command: .absolutePath(url.path), args: [])
  }

  func decide(_ decision: String) -> String {
    #"echo '{"decision": "\#(decision)", "reason": "r"}'"#
  }

  private var payload: HarnessHookPermissionPayload {
    HarnessHookPermissionPayload(
      tool: HarnessHookToolPayload(
        toolUseId: "t1", toolName: "Bash", toolTitle: "ls", toolKind: "execute",
        toolInput: .object(["command": .string("ls")])),
      options: [HarnessACPPermissionOption(optionId: "a", name: "Allow", kind: .allowOnce)])
  }

  func evaluate(
    _ hooks: [HarnessExtensionRuntimeHook], runner: HarnessHookRunner? = nil,
    token: HarnessHookRunner.CancellationToken = .init()
  ) throws -> HarnessHookPermissionEvaluation {
    let runner = runner ?? makeRunner()
    let payload = payload
    let context = context
    return try Support.awaitMain {
      await runner.evaluatePermission(
        payload, context: context, source: .fixed(hooks), token: token)
    }
  }

  func testAllowIsConfirmedAfterRemainingHandlersAndDenyShortCircuits() throws {
    let marker = scratch("after-deny")
    XCTAssertEqual(
      try evaluate([hook("allow", decide("allow")), hook("silent", "exit 0")]),
      .decided(.allow))
    XCTAssertEqual(
      try evaluate([hook("allow", decide("allow")), hook("ask", decide("ask"))]),
      .decided(.allow), "`ask` は意見なし")
    XCTAssertEqual(
      try evaluate([
        hook("allow", decide("allow")), hook("deny", decide("deny")),
        hook("after", ": > '\(marker)'"),
      ]),
      .decided(.deny))
    XCTAssertFalse(FileManager.default.fileExists(atPath: marker), "`deny` の後のハンドラは起動しない")
    XCTAssertEqual(try evaluate([]), .decided(.delegate))
  }

  func testFailedOrMalformedOutputDelegates() throws {
    let cases = [
      decide("allow") + "; exit 1",
      #"echo '{"decision": "allow", "extra": true}'"#,
      #"echo '{"decision": "allow", "reason": 1}'"#,
      #"echo '{"decision": "yes"}'"#,
      "echo '{}'",
      "echo 'allow'",
    ]
    for (index, body) in cases.enumerated() {
      XCTAssertEqual(try evaluate([hook("h\(index)", body)]), .decided(.delegate), body)
    }
  }

  func testHandlerCutOffByTimeOrOutputLimitDelegates() throws {
    var limits = HarnessHookRunner.Limits.standard
    limits.permissionTimeout = 0.3
    limits.maxStdoutBytes = 64
    let runner = HarnessHookRunner(limits: limits, pathProvider: { "/usr/bin:/bin" })

    XCTAssertEqual(
      try evaluate([hook("slow", "sleep 60; " + decide("allow"))], runner: runner),
      .decided(.delegate), "時間切れ")
    XCTAssertFalse(runner.hasActiveRuns, "時間切れの子は回収済み")
    XCTAssertEqual(
      try evaluate(
        [
          hook(
            "late",
            "late() { \(decide("allow")); exit 0; }; trap late TERM; sleep 60 & wait")
        ], runner: runner),
      .decided(.delegate), "時間切れの後に出した裁定は採らない")
    XCTAssertEqual(
      try evaluate(
        [hook("long", #"printf '{"decision": "allow"}%200s' ''"#)], runner: runner),
      .decided(.delegate), "出力上限を超えた出力は、先頭が裁定として読めても採らない")
  }

  func testFrequentLaneWaitsAndDropsBeyondLimitsWithoutBlockingMilestones() throws {
    let started = root.appendingPathComponent("started")
    let release = scratch("release")
    let milestone = scratch("milestone")
    try FileManager.default.createDirectory(at: started, withIntermediateDirectories: true)
    var limits = HarnessHookRunner.Limits.standard
    limits.frequent = .init(maxConcurrent: 1, maxQueued: 1)
    let logs = HookLogRecorder()
    let runner = HarnessHookRunner(
      limits: limits, pathProvider: { "/usr/bin:/bin" }, logSink: { logs.append($0) })
    let blocking = try hook(
      "blocking",
      """
      mktemp '\(started.path)/run.XXXXXX'
      while [ ! -e '\(release)' ]; do sleep 0.05; done
      """, event: .postToolUse)
    let count = { (try? FileManager.default.contentsOfDirectory(atPath: started.path).count) ?? 0 }
    let tool = HarnessHookToolPayload(
      toolUseId: "t1", toolName: "Bash", toolTitle: "ls", toolKind: nil, toolInput: nil)

    for _ in 0..<3 {
      runner.emit(
        .postToolUse(tool, status: .completed, result: .init(raw: nil, output: nil)),
        context: context, source: .fixed([blocking]))
    }
    pumpMain(until: { count() == 1 }, timeout: Support.timeout, "1 件目が起動する")
    XCTAssertTrue(holds(for: 0.5) { count() == 1 }, "並行上限を超えた分は先行の終了を待つ")
    XCTAssertEqual(logs.lines, ["[harness-hook] PostToolUse: dropped: frequent queue is full"])

    runner.emit(
      .sessionEnd(reason: .closed), context: context,
      source: .fixed([try hook("end", ": > '\(milestone)'", event: .sessionEnd)]))
    pumpMain(
      until: { FileManager.default.fileExists(atPath: milestone) }, timeout: Support.timeout,
      "ツール完了の枠が埋まっていても節目のフックは起動する")

    FileManager.default.createFile(atPath: release, contents: nil)
    pumpMain(until: { !runner.hasActiveRuns }, timeout: Support.timeout, "保留分まで実行し終える")
    XCTAssertEqual(count(), 2, "保留上限を超えた分は捨てる")
  }

  /// 順番待ちのフックも待ち、ほかの会話のフックは待たない。
  func testWaitingForAConversationCoversItsQueuedHooksOnly() throws {
    let release = scratch("release")
    let done = scratch("done")
    var limits = HarnessHookRunner.Limits.standard
    limits.milestone = .init(maxConcurrent: 1, maxQueued: 4)
    let runner = HarnessHookRunner(limits: limits, pathProvider: { "/usr/bin:/bin" })
    let other = HarnessHookSessionContext(
      conversationId: "C2", sessionId: "s1", cwd: "/tmp/work", kind: .claude, isRoot: true,
      role: nil)
    let started = scratch("started")
    let blocking = try hook(
      "blocking", ": > '\(started)'; while [ ! -e '\(release)' ]; do sleep 0.05; done",
      event: .stop)
    let last = try hook("last", ": > '\(done)'", event: .sessionEnd)
    runner.emit(.stop, context: other, source: .fixed([blocking]))
    pumpMain(
      until: { FileManager.default.fileExists(atPath: started) }, timeout: Support.timeout,
      "前提: 先行のフックが動く")
    let context = context
    Support.awaitMainVoid { await runner.waitForHooks(ofConversation: context.conversationId) }
    runner.emit(.sessionEnd(reason: .closed), context: context, source: .fixed([last]))
    var hasWaited = false
    Task { @MainActor in
      await runner.waitForHooks(ofConversation: context.conversationId)
      hasWaited = true
    }
    XCTAssertTrue(holds(for: 0.3) { !hasWaited }, "順番待ちのフックを待つ")

    FileManager.default.createFile(atPath: release, contents: nil)

    pumpMain(until: { hasWaited }, timeout: Support.timeout, "フックが終わると戻る")
    XCTAssertTrue(FileManager.default.fileExists(atPath: done))
    Support.awaitMainVoid { await runner.cancelAllAndWait() }
  }

  func testCancelDiscardsEarlierAllowAndStopsRunningHandler() throws {
    let ready = scratch("ready")
    let runner = makeRunner(timeout: 60)
    let token = HarnessHookRunner.CancellationToken()
    let hooks = [
      try hook("allow", decide("allow")),
      try hook("slow", ": > '\(ready)'; exec sleep 60"),
    ]
    let payload = payload
    let context = context
    var result: HarnessHookPermissionEvaluation?
    Task { @MainActor in
      result = await runner.evaluatePermission(
        payload, context: context, source: .fixed(hooks), token: token)
    }
    pumpMain(
      until: { FileManager.default.fileExists(atPath: ready) }, timeout: Support.timeout,
      "前提: 後続のハンドラが起動している")

    token.cancel()

    pumpMain(until: { result != nil }, timeout: Support.timeout, "取消で評価が戻る")
    XCTAssertEqual(result, .cancelled)
    XCTAssertFalse(runner.hasActiveRuns)
  }

  func testMarkTerminatingStopsRunningHandlerAndRejectsLaterRuns() throws {
    let ready = scratch("ready")
    let emitted = scratch("emitted")
    let runner = makeRunner(timeout: 60)
    let hooks = [try hook("slow", ": > '\(ready)'; exec sleep 60")]
    let payload = payload
    let context = context
    var result: HarnessHookPermissionEvaluation?
    Task { @MainActor in
      result = await runner.evaluatePermission(
        payload, context: context, source: .fixed(hooks), token: .init())
    }
    pumpMain(
      until: { FileManager.default.fileExists(atPath: ready) }, timeout: Support.timeout,
      "前提: ハンドラが起動している")

    runner.markTerminating()
    runner.emit(
      .stop, context: context,
      source: .fixed([try hook("late", ": > '\(emitted)'", event: .stop)]))
    Support.awaitMainVoid { await runner.cancelAllAndWait() }

    pumpMain(until: { result != nil }, timeout: Support.timeout, "終了で評価が戻る")
    XCTAssertEqual(result, .terminating)
    XCTAssertFalse(runner.hasActiveRuns)
    XCTAssertFalse(FileManager.default.fileExists(atPath: emitted), "終了処理の開始後は起動しない")
  }

  func testNonBlockingHandlerReceivesPayloadInPackageRootWithSanitizedEnvironment() throws {
    let output = scratch("out")
    let bin = root.appendingPathComponent("bin")
    try ExtensionCatalogFixture.executable(
      at: bin.appendingPathComponent("record"),
      """
      cat > '\(output).json'
      pwd -P > '\(output).pwd'
      printf '%s|%s|%s' "$PLUGIN_ROOT" "$PATH" "${ORBE_TAB-unset}" > '\(output).env'
      """)
    let hook = HarnessExtensionRuntimeHook(
      event: .userPromptSubmit, source: .user, plugin: "kit", pluginRootPath: bin.path,
      command: .bareCommand("record"), args: [])
    let runner = HarnessHookRunner(pathProvider: { "\(bin.path):/usr/bin:/bin" })
    TestEnvironment.set(["ORBE_TAB": "tab"])

    runner.emit(
      .userPromptSubmit(prompt: "こんにちは", skill: "kit:review"),
      context: HarnessHookSessionContext(
        conversationId: "C1", sessionId: "s2", cwd: "/tmp/work", kind: .codex, isRoot: false,
        role: "kit:worker"),
      source: .fixed([hook]))
    pumpMain(until: { !runner.hasActiveRuns }, timeout: Support.timeout, "ハンドラが記録を書き終える")
    Support.awaitMainVoid { await runner.cancelAllAndWait() }

    let json = try XCTUnwrap(
      HarnessJSONValue.parse(line: Data(contentsOf: URL(fileURLWithPath: output + ".json"))))
    XCTAssertEqual(
      json,
      .object([
        "hook_event_name": .string("UserPromptSubmit"), "session_id": .string("C1:s2"),
        "conversation_id": .string("C1"), "cwd": .string("/tmp/work"), "cli": .string("codex"),
        "is_root": .bool(false), "role": .string("kit:worker"), "prompt": .string("こんにちは"),
        "skill": .string("kit:review"),
      ]))
    let pwd = try String(contentsOfFile: output + ".pwd", encoding: .utf8)
    let physical = try XCTUnwrap(realpath(bin.path, nil))
    defer { free(physical) }
    XCTAssertEqual(pwd.trimmingCharacters(in: .newlines), String(cString: physical))
    XCTAssertEqual(
      try String(contentsOfFile: output + ".env", encoding: .utf8),
      "\(bin.path)|\(bin.path):/usr/bin:/bin|unset")
  }
}
