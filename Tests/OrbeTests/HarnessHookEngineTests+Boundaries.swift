import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// `Stop` は親が子を待たずに止まった時点でだけ発火することと、`allowOnce` の無い自前ツールの許可要求を
/// `Allow all` ではフックなしで自動許可することを守る。
///
/// 壊れると何が起きるか。子の報告のたびに `Stop` が重複して発火する。`Allow all` の会話が自前ツールの許可確認で止まる。
extension HarnessHookEngineTests {
  private typealias Support = HarnessEngineTestSupport

  func testStopFiresOnceWhenParentStopsAfterChildReports() throws {
    let provider = StubHarnessContextProvider()
    provider.registerRole(.init(identity: .init(name: "worker", source: .user)))
    provider.hookSource = .fixed(try recordingHooks([.stop]))
    let hub = try startHub(provider: provider, runner: HarnessHookRunner())
    defer { Support.shutdown(hub) }

    hub.submitHuman(
      try Support.toolLine("Agent", ["role": "worker", "prompt": "!permission gate-s2\n!say ok"]))
    let gate = try Support.waitForPermission(in: hub, title: "gate-s2", sessionId: "s2")
    Support.waitForOutcomes(in: hub, sessionId: "s1", atLeast: 1)
    XCTAssertEqual(hub.sessionSnapshot(id: "s1")?.waits, [.child("s2")])
    XCTAssertTrue(holds(for: 0.5) { self.recorded().isEmpty }, "子を待つ親の完了では発火しない")

    try hub.answer(inquiryId: gate.id, with: .permission(optionId: "allow"))
    Support.waitForOutcomes(in: hub, sessionId: "s1", atLeast: 2)
    awaitRecorded(count: 1, "子の報告を受けた親が止まった時点で 1 回")
  }

  func testSelfToolWithoutAllowOnceIsAutoApprovedUnderAllowAllWithoutHooks() throws {
    let ran = TestScratch.caseDir.appendingPathComponent("ran").path
    let provider = StubHarnessContextProvider()
    provider.hookSource = .fixed([
      try permissionHook("deny", #": > '\#(ran)'; echo '{"decision":"deny"}'"#)
    ])
    let hub = try startHub(
      provider: provider, runner: HarnessHookRunner(), kind: .codex, approvalPolicy: .never)
    defer { Support.shutdown(hub) }

    let options = #"[{"optionId":"always","name":"Always","kind":"allow_always"}]"#
    hub.submitHuman(
      "!permission-custom \(options) Skill " + #"{"server":"orbeharness","tool":"Skill"}"#)
    Support.waitForOutcomes(in: hub, atLeast: 1)

    XCTAssertTrue(Support.messages(in: hub, sessionId: "s1").hasSuffix("permission: always"))
    XCTAssertTrue(hub.entries(forSession: "s1").contains(.autoApproved(title: "Skill")))
    XCTAssertFalse(FileManager.default.fileExists(atPath: ran), "自前ツールにはフックを起動しない")
  }
}
