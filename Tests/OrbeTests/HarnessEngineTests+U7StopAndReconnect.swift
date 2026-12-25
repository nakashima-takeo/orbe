import Darwin
import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessEngineTests {
  private typealias Support = HarnessEngineTestSupport
  private typealias AdapterSupport = HarnessAdapterTestSupport

  func testStopWithPositiveCancelGraceReapsUnresponsiveChildWithoutDeadlock() throws {
    let dir = TestScratch.caseDir
    let promptFlag = dir.appendingPathComponent("grace-prompt").path
    let cancelFlag = dir.appendingPathComponent("grace-cancel").path
    let termFlag = dir.appendingPathComponent("grace-term").path
    let pidPath = dir.appendingPathComponent("grace.pid").path

    let script = try Self.makeUnresponsiveCancelACPScript(
      named: "unresponsive_cancel.py",
      promptFlag: promptFlag,
      cancelFlag: cancelFlag,
      termFlag: termFlag,
      pidFile: pidPath
    )
    let registry = HarnessHubRegistry()
    defer { Support.shutdownAll(registry) }

    let hub = try Support.awaitMain {
      try await registry.openNew(
        Support.makeOptions(
          launcher: { _ in
            .init(executable: script, arguments: [], environment: ["PATH": "/usr/bin:/bin"])
          },
          cancelGrace: 0.2))
    }
    let pid = try HarnessTestSupport.waitForPid(atPath: pidPath)
    defer { _ = kill(pid, SIGKILL) }

    hub.submitHuman("hang-and-ignore-cancel")
    pumpMain(until: { FileManager.default.fileExists(atPath: promptFlag) }, "ターン実行中へ到達")

    var stopped = false
    let stopTask = Task { @MainActor in
      await registry.shutdown(conversationId: hub.conversationId)
      stopped = true
    }
    defer { stopTask.cancel() }

    pumpMain(until: { stopped }, timeout: 5, "cancelGrace 経過後にデッドロックせず停止完了")
    XCTAssertTrue(
      FileManager.default.fileExists(atPath: cancelFlag), "停止前に session/cancel が送信されている")
    XCTAssertTrue(
      FileManager.default.fileExists(atPath: termFlag), "猶予経過後に closeConnection から SIGTERM が届く")
    XCTAssertTrue(HarnessTestSupport.waitForProcessExit(pid), "応答しない子プロセスが回収される")
    XCTAssertFalse(registry.hasAnyLiveEntries)
  }

  func testDormantChildCancelReconnectingProtectsAdapterUntilProcessReaped() throws {
    let adaptersDir = try harnessAdaptersFolder()
    let dir = TestScratch.caseDir
    let holdChildInit = dir.appendingPathComponent("dormant-child-hold-init").path
    let childTerm = dir.appendingPathComponent("dormant-child-term").path
    let childAllow = dir.appendingPathComponent("dormant-child-allow").path
    let childPidPath = dir.appendingPathComponent("dormant-child.pid").path
    let childGateScript = try Self.makeTimedGatedACPScript(
      named: "dormant_child_inuse_gate.py",
      termFlag: childTerm,
      allowExit: childAllow,
      pidFile: childPidPath,
      holdInitializeUntil: holdChildInit
    )
    defer {
      FileManager.default.createFile(atPath: holdChildInit, contents: Data())
      FileManager.default.createFile(atPath: childAllow, contents: Data())
    }

    let registry = HarnessHubRegistry()
    defer { Support.shutdownAll(registry) }
    let manager = AdapterSupport.makeTestAdapterManager(
      transport: StubHarnessAdapterHTTPTransport(),
      isKindInUse: { [weak registry] kind in registry?.isKindInUse(kind) ?? true })
    let gateCodex = LockedBox(false)
    let hub = try openHubWithDormantCodexChild(
      registry: registry, gateCodex: gateCodex, childGateScript: childGateScript)

    hub.submitHuman(try Support.toolLine("Agent", ["role": "helper", "prompt": "!say warm-up"]))
    pumpMain(
      until: {
        Support.outcomeCount(in: hub, sessionId: "s1") >= 2
          && hub.sessionSnapshot(id: "s2")?.isConnected == false
          && hub.sessionSnapshot(id: "s2")?.agentSessionId != nil
      },
      timeout: Support.timeout,
      "子 s2 が完了・休眠し agentSessionId が確定")

    let codexStale = try seedCodexStaleGeneration(in: adaptersDir)

    gateCodex.set(true)
    hub.submitHuman(
      try Support.toolLine("Agent", ["resume": "s2", "prompt": "!say stalled-reconnect"]))
    let childPid = try HarnessTestSupport.waitForPid(atPath: childPidPath)
    defer { _ = kill(childPid, SIGKILL) }
    pumpMain(
      until: { hub.sessionSnapshot(id: "s2")?.state == .connecting }, "休眠子 s2 再接続 .connecting")

    let gate = ReconnectGate(
      termFlag: childTerm, allowExit: childAllow, pid: childPid, staleGeneration: codexStale)
    try assertCancelReconnectingProtectsStaleUntilReaped(
      hub: hub, registry: registry, manager: manager, gate: gate)
  }

  private struct ReconnectGate {
    let termFlag: String
    let allowExit: String
    let pid: pid_t
    let staleGeneration: URL
  }

  private func seedCodexStaleGeneration(in adaptersDir: URL) throws -> URL {
    try AdapterSupport.seedManagedBinary(
      in: adaptersDir, seed: .init(kind: .codex, version: "1.0.0"))
    let codexStale = adaptersDir.appendingPathComponent(
      "codex/versions/\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: codexStale, withIntermediateDirectories: true)
    return codexStale
  }

  private func assertCancelReconnectingProtectsStaleUntilReaped(
    hub: HarnessHub,
    registry: HarnessHubRegistry,
    manager: HarnessAdapterManager,
    gate: ReconnectGate
  ) throws {
    _ = hub.interrupt()
    XCTAssertNotEqual(
      hub.sessionSnapshot(id: "s2")?.state, .connecting,
      "cancelReconnecting() により同期で process == .none へ離脱する")
    pumpMain(until: { FileManager.default.fileExists(atPath: gate.termFlag) }, "再接続子へ SIGTERM 到達")

    XCTAssertTrue(
      registry.isKindInUse(.codex),
      "cancelReconnecting 後もプロセス回収完了まで activeConnectCount により isKindInUse == true")
    Support.awaitMainVoid { await manager.pruneUnusedGenerations(for: [.codex]) }
    XCTAssertTrue(
      FileManager.default.fileExists(atPath: gate.staleGeneration.path),
      "再接続中断の回収待ち中も codex 旧世代を保護する")

    FileManager.default.createFile(atPath: gate.allowExit, contents: Data())
    pumpMain(until: { !registry.isKindInUse(.codex) }, "再接続子回収完了で codex 未使用へ復帰")
    XCTAssertTrue(HarnessTestSupport.waitForProcessExit(gate.pid))
    Support.awaitMainVoid { await manager.pruneUnusedGenerations(for: [.codex]) }
    XCTAssertFalse(
      FileManager.default.fileExists(atPath: gate.staleGeneration.path),
      "回収完了後は codex 旧世代を回収できる")
  }

  private func openHubWithDormantCodexChild(
    registry: HarnessHubRegistry,
    gateCodex: LockedBox<Bool>,
    childGateScript: String
  ) throws -> HarnessHub {
    let provider = StubHarnessContextProvider()
    provider.registerRole(
      HarnessRoleDefinition(
        identity: HarnessRoleIdentity(name: "helper", source: .user),
        instructions: "help"))
    Support.assignRoles(registry, ["helper": Support.fake(.codex)])
    let longKill = HarnessProcess.Timing(killGrace: 30, drainGrace: 0.2, exitWaitGrace: 1)
    return try Support.awaitMain {
      try await registry.openNew(
        Support.makeOptions(
          kind: .claude,
          launcher: { kind in
            if kind == .codex, gateCodex.get() {
              return .init(
                executable: childGateScript, arguments: [], environment: ["PATH": "/usr/bin:/bin"])
            }
            return try await Support.fakeLauncher()(kind)
          },
          contextProvider: provider, processTiming: longKill, cancelGrace: 0))
    }
  }

  private static func makeUnresponsiveCancelACPScript(
    named name: String,
    promptFlag: String,
    cancelFlag: String,
    termFlag: String,
    pidFile: String
  ) throws -> String {
    let lines: [String] = [
      "import json, os, signal, sys",
      HarnessTestSupport.signalSafeStdinReader,
      "def write_atomic(path, text):",
      "  with open(path + '.tmp', 'w') as f: f.write(text)",
      "  os.replace(path + '.tmp', path)",
      "def on_term(_sig, _frame):",
      "  write_atomic(\(Self.jsonLiteral(termFlag)), '1')",
      "  os._exit(0)",
      "signal.signal(signal.SIGTERM, on_term)",
      "write_atomic(\(Self.jsonLiteral(pidFile)), str(os.getpid()))",
      "caps = {'sessionCapabilities':{'resume':{},'systemPrompt':{}}}",
      "init_res = {'protocolVersion':1,'agentInfo':{'name':'py','version':'1'},'agentCapabilities':caps}",
      "for line in iter_stdin_lines():",
      "  msg = json.loads(line)",
      "  method, mid = msg.get('method'), msg.get('id')",
      "  if method == 'initialize':",
      "    print(json.dumps({'jsonrpc':'2.0','id':mid,'result':init_res}), flush=True)",
      "  elif method in ('session/new', 'session/resume'):",
      "    mo = \(HarnessTestSupport.defaultModeConfigOptionPython)",
      "    print(json.dumps({'jsonrpc':'2.0','id':mid,'result':{'sessionId':'s1','configOptions':[mo]}}), flush=True)",
      "  elif method == 'session/set_config_option':",
      "    mo['currentValue'] = msg['params']['value']",
      "    print(json.dumps({'jsonrpc':'2.0','id':mid,'result':{'configOptions':[mo]}}), flush=True)",
      "  elif method == 'session/prompt':",
      "    write_atomic(\(Self.jsonLiteral(promptFlag)), '1')",
      "  elif method == 'session/cancel':",
      "    write_atomic(\(Self.jsonLiteral(cancelFlag)), '1')",
    ]
    return try HarnessTestSupport.makePythonScript(named: name, body: lines.joined(separator: "\n"))
  }
}
