import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessAutoFallbackEngineTests {
  func testDormantAgyChildBlocksResumeAtDifferentTargetOutsideRecoveryWait() throws {
    let originalLog = HarnessRequestLog()
    let otherLog = TestScratch.caseDir.appendingPathComponent("other-direct-resume.jsonl")
    let original = try Support.awaitMain {
      try await Support.fakeLauncher(defaultArgs: originalLog.launchArguments)(.agy)
    }
    let replacement = try Support.awaitMain {
      try await Support.fakeLauncher(defaultArgs: ["--dump-requests", otherLog.path])(.agy)
    }
    for (hasFallback, pinned) in [(false, false), (true, false), (true, true)] {
      originalLog.clear()
      try? FileManager.default.removeItem(at: otherLog)
      var current = original
      var agyLaunches = 0
      let chain = hasFallback ? [Support.fake(.agy), Support.fake(.codex)] : [Support.fake(.agy)]
      let (hub, _) = try startHub(
        kind: .codex, chain: chain,
        launcher: { kind in
          guard kind == .agy else { return try await Support.fakeLauncher()(kind) }
          agyLaunches += 1
          return current
        })
      defer { Support.shutdown(hub) }
      hub.recoveryServices.agyAdapterCommand = { current }
      hub.submitHuman(try Support.toolLine("Agent", ["cli": "agy", "prompt": "!say 初回"]))
      Support.waitForOutcomes(in: hub, atLeast: 2)
      pumpMain(until: { Probe.entries(hub, "s2").contains(.released(exited: false)) }, "子の休止")
      XCTAssertEqual(agyLaunches, 1)
      if pinned {
        try pinChildSession("s2", in: hub)
      }
      current = replacement
      hub.submitHuman(try Support.toolLine("Agent", ["resume": "s2", "prompt": "!say 再開"]))
      Support.waitForOutcomes(in: hub, atLeast: 4)
      XCTAssertEqual(agyLaunches, 1, "計画段階で除外され接続自体を試行しない")
      XCTAssertFalse(FileManager.default.fileExists(atPath: otherLog.path))
      XCTAssertEqual(
        originalLog.all.filter { $0["method"] == .string("session/resume") }.count, 0)
      if hasFallback && !pinned {
        XCTAssertEqual(hub.sessionSnapshot(id: "s2")?.kind, .codex)
        guard case .completed = Probe.outcomes(hub, "s2").last else {
          return XCTFail("フォールバック先で完了するべき: \(Probe.outcomes(hub, "s2"))")
        }
      } else {
        guard case .failed(_, _, let detail?) = Probe.outcomes(hub, "s2").last else {
          return XCTFail("別実行先での再開は失敗するべき: \(Probe.outcomes(hub, "s2"))")
        }
        XCTAssertEqual(detail.candidates.map(\.reason), [.adapterUnavailable])
      }
    }
  }

  private func pinChildSession(_ id: String, in hub: HarnessHub) throws {
    let child = try XCTUnwrap(hub.sessionById[id])
    let pinnedChild = HarnessSession(
      config: .init(
        id: child.id, seq: child.seq, kind: .agy, parent: hub.rootSession,
        agentIdentity: child.agentIdentity, requestedInitialModel: child.currentModel,
        requestedInitialModelMode: .required, restoredModel: child.currentModel,
        restoredAgentSessionId: child.agentSessionId, restoredEntries: child.transcript.committed,
        effort: nil, initialAgentDefinition: nil, autoFallbackDisabled: true),
      host: hub)
    pinnedChild.agentSession = child.agentSession
    hub.sessionById[id] = pinnedChild
    if let index = hub.sessionList.firstIndex(where: { $0.id == id }) {
      hub.sessionList[index] = pinnedChild
    }
  }

  func testRewoundAgyChildBlocksResumeAtDifferentTarget() throws {
    let originalLog = HarnessRequestLog()
    let otherLog = TestScratch.caseDir.appendingPathComponent("other-rewound-resume.jsonl")
    let original = try Support.awaitMain {
      try await Support.fakeLauncher(
        defaultArgs: ["--context-positions"] + originalLog.launchArguments)(.agy)
    }
    let replacement = try Support.awaitMain {
      try await Support.fakeLauncher(
        defaultArgs: ["--context-positions", "--dump-requests", otherLog.path])(.agy)
    }
    var current = original
    var agyLaunches = 0
    let (hub, _) = try startHub(
      kind: .codex, chain: [Support.fake(.agy)],
      launcher: { kind in
        if kind == .agy {
          agyLaunches += 1
          return current
        }
        return try await Support.fakeLauncher(defaultArgs: ["--context-positions"])(kind)
      })
    defer { Support.shutdown(hub) }
    hub.recoveryServices.agyAdapterCommand = { current }
    hub.submitHuman(try Support.toolLine("Agent", ["cli": "agy", "prompt": "!say 1 回目"]))
    Support.waitForOutcomes(in: hub, atLeast: 2)
    pumpMain(until: { hub.canRewind }, timeout: Support.timeout, "1 回目の完了")
    let resuming = try Support.toolLine("Agent", ["resume": "s2", "prompt": "!say 2 回目"])
    hub.submitHuman(resuming)
    Support.waitForOutcomes(in: hub, atLeast: 4)
    pumpMain(
      until: { hub.canRewind && Probe.entries(hub, "s2").contains(.released(exited: false)) },
      timeout: Support.timeout, "2 回目の完了と子の休止")
    let launchesBeforeRewind = agyLaunches
    let last = try XCTUnwrap(HarnessRewindPoint.all(in: hub.entries(forSession: "s1")).last)

    current = replacement
    try Support.awaitMain { try await hub.rewind(to: last.entryIndex, sending: resuming) }
    Support.waitForOutcomes(in: hub, atLeast: 4)
    XCTAssertEqual(agyLaunches, launchesBeforeRewind, "計画段階で除外され接続自体を試行しない")
    XCTAssertFalse(FileManager.default.fileExists(atPath: otherLog.path))
    guard case .failed(_, _, let detail?) = Probe.outcomes(hub, "s2").last else {
      return XCTFail("巻き戻し後の別実行先への再開は失敗するべき: \(Probe.outcomes(hub, "s2"))")
    }
    XCTAssertEqual(detail.candidates.map(\.reason), [.adapterUnavailable])
  }

  func testDormantAgyChildConnectBlocksMismatchedLaunchTargetAfterPlanCheck() throws {
    let originalLog = HarnessRequestLog()
    let otherLog = TestScratch.caseDir.appendingPathComponent("other-connect-race.jsonl")
    try? FileManager.default.removeItem(at: otherLog)
    let original = try Support.awaitMain {
      try await Support.fakeLauncher(defaultArgs: originalLog.launchArguments)(.agy)
    }
    let replacement = try Support.awaitMain {
      try await Support.fakeLauncher(defaultArgs: ["--dump-requests", otherLog.path])(.agy)
    }
    var launchCommand = original
    let (hub, _) = try startHub(
      kind: .codex, chain: [Support.fake(.agy)],
      launcher: { kind in
        guard kind == .agy else { return try await Support.fakeLauncher()(kind) }
        return launchCommand
      })
    defer { Support.shutdown(hub) }
    hub.recoveryServices.agyAdapterCommand = { original }
    hub.submitHuman(try Support.toolLine("Agent", ["cli": "agy", "prompt": "!say 初回"]))
    Support.waitForOutcomes(in: hub, atLeast: 2)
    pumpMain(until: { Probe.entries(hub, "s2").contains(.released(exited: false)) }, "子の休止")
    launchCommand = replacement
    hub.submitHuman(try Support.toolLine("Agent", ["resume": "s2", "prompt": "!say 再開"]))
    Support.waitForOutcomes(in: hub, atLeast: 4)
    XCTAssertFalse(FileManager.default.fileExists(atPath: otherLog.path))
    XCTAssertEqual(
      originalLog.all.filter { $0["method"] == .string("session/resume") }.count, 0)
    guard case .failed = Probe.outcomes(hub, "s2").last else {
      return XCTFail("接続直前の別実行先への差し替わりは失敗するべき: \(Probe.outcomes(hub, "s2"))")
    }
  }
}
