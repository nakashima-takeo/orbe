import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessRewindTests {
  func testAnUtteranceSentIntoARunningTurnIsRewoundOnlyWithThatTurn() throws {
    for kind in HarnessAgentKind.allCases {
      let hub = try openSteerable(kind)
      say("りんご", in: hub)
      let request = "みかん\n!await-steer\n!say 途中\n!await-steer"
      Support.startSteerableTurn(request, in: hub)
      try steer("もも", into: hub)
      pumpMain(
        until: { hub.pendingEntries(forSession: "s1") == [.message(text: "途中")] },
        timeout: Support.timeout, "\(kind): 応答の途中")
      try steer("すもも\n!say はい", into: hub)
      awaitRest(of: hub)
      say("ぶどう", in: hub)

      XCTAssertEqual(
        HarnessRewindPoint.all(in: hub.entries(forSession: "s1")).map(\.text),
        ["りんご\n!say はい", request, "ぶどう\n!say はい"], "\(kind)")

      try rewind(hub, to: "ぶどう", sending: "!recall")
      assertMemory(of: hub, has: ["りんご", "みかん", "もも", "すもも"], lacks: ["ぶどう"], "\(kind)")

      try rewind(hub, to: "みかん", sending: "!recall")
      assertMemory(of: hub, has: ["りんご"], lacks: ["みかん", "もも"], "\(kind)")
    }
  }

  func testAnUtteranceSentIntoAnInterruptedTurnIsToldAgainOnlyWhileThatTurnRemains() throws {
    for (target, expected) in [("ぶどう", 1), ("みかん", 0)] {
      let hub = try openSteerable(.codex)
      say("りんご", in: hub)
      Support.startSteerableTurn("みかん\n!await-steer\n!hang", in: hub)
      try steer("もも", into: hub)
      hub.interrupt()
      awaitRest(of: hub)
      XCTAssertEqual(
        hub.rootSession.inbox.map { $0.delivery.text.contains("もも") }, [true],
        "前提: 中断通知が、割り込んだ発言を添えて次の発話を待つ")
      if target == "ぶどう" { say("ぶどう", in: hub) }

      try rewind(hub, to: target, sending: "!recall")

      assertMemory(of: hub, has: ["りんご"], lacks: [target], target)
      XCTAssertEqual(countInMemory(of: hub, "もも"), expected, target)
    }
  }

  func testAnUtteranceAfterAToolIsRestorableOnlyWhenTheAgentKnowsItsResult() throws {
    struct Case {
      let name: String
      let kind: HarnessAgentKind
      let isRestorable: Bool
      let prepare: (HarnessHub) throws -> Void
    }
    let cases = [
      Case(
        name: "応答が終わった後に完了したツール", kind: .codex, isRestorable: true,
        prepare: finishingToolAfterTurn),
      Case(
        name: "子を待っている間に応答を中断して閉じたツール", kind: .agy, isRestorable: false,
        prepare: interruptingToolWhileWaitingForChild),
      Case(
        name: "割り込んだ後のツール", kind: .agy, isRestorable: false,
        prepare: { try self.interrupt($0, during: "!await-steer\n!ran 確認") }),
      Case(
        name: "割り込んだ後のツールと、その後の回答", kind: .agy, isRestorable: true,
        prepare: { try self.interrupt($0, during: "!await-steer\n!ran 確認\n!say 返事") }),
      Case(
        name: "割り込みの無い応答の、回答の後のツール", kind: .agy, isRestorable: true,
        prepare: { try self.interrupt($0, during: "!ran 確認") }),
    ]
    for testCase in cases {
      let hub = try openSteerable(testCase.kind)
      say("りんご", in: hub)
      try testCase.prepare(hub)
      say("ぶどう", in: hub)

      let index = try XCTUnwrap(rewindPoint("ぶどう", in: hub)).entryIndex
      let selection = HarnessRewindSelection.at(entryIndex: index, in: hub.sessionHistories)
      XCTAssertEqual(selection?.isRestorable, testCase.isRestorable, testCase.name)

      guard selection?.isRestorable == true else { continue }
      try rewind(hub, to: "ぶどう", sending: "!recall")
      assertMemory(of: hub, has: ["みかん"], lacks: ["ぶどう"], testCase.name)
    }
  }

  private func finishingToolAfterTurn(_ hub: HarnessHub) throws {
    send("みかん\n!running t1 確認\n!say はい", in: hub)
    let session = hub.rootSession
    session.makeACPEvents(token: session.connectionToken).onUpdate(
      .toolCallUpdate(
        HarnessACPToolCallInfo(
          toolCallId: "t1", title: nil, name: nil, kind: nil, status: .completed, content: nil,
          rawInput: nil, meta: nil)))
    XCTAssertEqual(lastEntryTypes(3, in: hub), ["outcome", "context-position", "tool"], "前提")
  }

  private func interruptingToolWhileWaitingForChild(_ hub: HarnessHub) throws {
    send(try startChild("!permission 子の作業"), in: hub)
    _ = try Support.waitForPermission(in: hub, title: "子の作業")
    hub.submitHuman("みかん\n!running t1 確認\n!hang")
    pumpMain(
      until: { !hub.pendingEntries(forSession: "s1").isEmpty }, timeout: Support.timeout, "ツールの開始")
    hub.interrupt()
    awaitRest(of: hub)
    XCTAssertEqual(lastEntryTypes(3, in: hub), ["cancelled", "tool", "outcome"], "前提")
  }

  private func interrupt(_ hub: HarnessHub, during script: String) throws {
    Support.startSteerableTurn("みかん\n!say 途中\n\(script)\n!hang", in: hub)
    if script.hasPrefix("!await-steer") { try steer("もも", into: hub) }
    let speech = script.hasSuffix("返事") ? [HarnessPendingEntry.message(text: "返事")] : []
    pumpMain(
      until: {
        hub.entries(forSession: "s1").contains { $0.entryType == "tool" }
          && hub.pendingEntries(forSession: "s1") == speech
      }, timeout: Support.timeout, "応答の途中")
    hub.interrupt()
    awaitRest(of: hub)
  }

  private func openSteerable(_ kind: HarnessAgentKind) throws -> HarnessHub {
    try open(kind, kind == .agy ? [] : ["--steering"])
  }

  private func steer(_ text: String, into hub: HarnessHub) throws {
    try Support.queueAndSendNow(text, in: hub)
    pumpMain(
      until: { hub.queuedHumanInputs.isEmpty }, timeout: Support.timeout, "割り込みの受理: \(text)")
  }

  private func lastEntryTypes(_ count: Int, in hub: HarnessHub) -> [String] {
    hub.entries(forSession: "s1").suffix(count).map(\.entryType)
  }
}
