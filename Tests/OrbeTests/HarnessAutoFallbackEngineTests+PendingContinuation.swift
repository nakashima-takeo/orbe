import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessAutoFallbackEngineTests {
  func testPendingTurnContinuationSurvivesClosingWindowAndExcludesUnreadyStates() throws {
    let dir = TestScratch.caseDir
    let termFlag = dir.appendingPathComponent("cont-close.term").path
    let allowExit = dir.appendingPathComponent("cont-close.allow").path
    let holdInit = dir.appendingPathComponent("cont-init.go").path
    FileManager.default.createFile(atPath: holdInit, contents: Data())

    let useGated = LockedBox(false)
    let hub = try startHubForClosingAndConnectingBoundaries(
      termFlag: termFlag, allowExit: allowExit, holdInit: holdInit, useGated: useGated)
    defer {
      FileManager.default.createFile(atPath: allowExit, contents: Data())
      FileManager.default.createFile(atPath: holdInit, contents: Data())
      Support.shutdown(hub)
    }

    let askParent = try Support.toolLine("AskParent", ["question": "確認"])
    hub.submitHuman(try Support.toolLine("Agent", ["agent": "worker", "prompt": askParent]))
    pumpMain(
      until: { hub.sessionSnapshot(id: "s2")?.state == .waitingParent && !hub.hasRunningTurn },
      timeout: Support.timeout, "子 s2 が親待ちで静止する")

    useGated.set(true)
    hub.submitHuman(try Support.toolLine("Agent", ["agent": "gated", "prompt": "ok"]))
    pumpMain(
      until: {
        FileManager.default.fileExists(atPath: termFlag)
          && hub.sessionById["s3"]?.process == .closing
          && !hub.hasRunningTurn
      },
      timeout: Support.timeout, "子 s3 が .closing 待機窓に入る")

    let closingChild = try XCTUnwrap(hub.sessionById["s3"])
    let budget = makeContinuationBudget()
    XCTAssertEqual(hub.deadlockedChildIds, ["s2"], "前提: 継続ターン待ちが無ければ親待ち子 s2 が膠着対象")

    closingChild.pendingTurnContinuation = (budget, .recovered)
    XCTAssertTrue(closingChild.hasPendingTurnContinuation, ".closing 中も継続ターン待ちとして扱う")
    XCTAssertEqual(hub.sessionSnapshot(id: "s3")?.state, .working, ".closing 中も .working を維持する")
    XCTAssertTrue(hub.hasRunningTurn, ".closing 中も中断導線を閉じない")
    XCTAssertTrue(closingChild.hasContinuousActivity, ".closing 中も連続稼働を途切れさせない")
    XCTAssertTrue(hub.deadlockedChildIds.isEmpty, ".closing 中に親待ち子を膠着へ誤判定しない")

    FileManager.default.createFile(atPath: allowExit, contents: Data())
    pumpMain(
      until: { closingChild.process == .none && closingChild.pendingTurnContinuation == nil },
      timeout: Support.timeout, "解放完了で .none へ移り継続ターン待ちが回収される")
    pumpMain(until: { !hub.hasRunningTurn }, timeout: Support.timeout, "失敗報告後の親ターンが完了する")
    closingChild.pendingTurnContinuation = (budget, .recovered)
    XCTAssertFalse(closingChild.hasPendingTurnContinuation, ".none では継続ターン待ちとみなさない")
    XCTAssertNotEqual(hub.sessionSnapshot(id: "s3")?.state, .working)
    XCTAssertFalse(hub.hasRunningTurn)
    XCTAssertEqual(hub.deadlockedChildIds, ["s2"])
    closingChild.pendingTurnContinuation = nil

    try? FileManager.default.removeItem(atPath: holdInit)
    hub.submitHuman(try Support.toolLine("Agent", ["resume": "s3", "prompt": "再開"]))
    pumpMain(
      until: { closingChild.process == .connecting },
      timeout: Support.timeout, "子 s3 が再接続中の .connecting に入る")
    closingChild.pendingTurnContinuation = (budget, .recovered)
    XCTAssertFalse(closingChild.hasPendingTurnContinuation, ".connecting では継続ターン待ちとみなさない")
    XCTAssertEqual(hub.sessionSnapshot(id: "s3")?.state, .connecting)
    closingChild.pendingTurnContinuation = nil
  }

  private func startHubForClosingAndConnectingBoundaries(
    termFlag: String, allowExit: String, holdInit: String, useGated: LockedBox<Bool>
  ) throws -> HarnessHub {
    let gatedScript = try HarnessEngineTests.makeTimedGatedACPScript(
      named: "cont_closing_gate.py", termFlag: termFlag, allowExit: allowExit,
      holdInitializeUntil: holdInit)
    let provider = StubHarnessContextProvider()
    provider.registerAgent(.init(identity: .init(name: "gated", source: .user)))
    provider.registerAgent(.init(identity: .init(name: "worker", source: .user)))
    let longKill = HarnessProcess.Timing(killGrace: 30, drainGrace: 0.2, exitWaitGrace: 1)
    return try Support.awaitMain {
      try await HarnessHub.start(
        Support.makeOptions(
          kind: .claude, model: nil,
          launcher: { kind in
            if useGated.get() {
              return HarnessAdapterCommand(
                executable: gatedScript, arguments: [], environment: ["PATH": "/usr/bin:/bin"])
            }
            return HarnessAdapterCommand(
              executable: HarnessTestSupport.fakeACPPath,
              arguments: ["--cli-style", kind.rawValue], environment: ["PATH": "/usr/bin:/bin"])
          },
          contextProvider: provider, processTiming: longKill))
    }
  }
}
