import Foundation
import XCTest

@testable import Orbe

extension HarnessStreamStateAndMappingTests {
  func testUnconnectedSessionShowsTheEffortOfItsLastCompletedTurnOnTheSameModel() {
    func completed(
      _ kind: HarnessAgentKind, _ model: String, _ effort: String?
    ) -> HarnessEntry {
      .outcome(
        .completed(
          waits: [], reportedTo: nil, held: false,
          meta: HarnessTurnMeta(kind: kind, model: model, effort: effort, durationMs: 1)))
    }
    let latest = completed(.codex, "gpt-5.4", "high")
    let cases: [(entries: [HarnessEntry], effort: String?)] = [
      ([completed(.codex, "gpt-5.4", "low"), latest], "high"),
      ([latest, .cancelled(cause: .interrupt, waits: [])], "high"),
      ([latest, completed(.codex, "gpt-5.2", "low")], nil),
      ([latest, completed(.claude, "gpt-5.4", "low")], nil),
      ([latest, completed(.codex, "gpt-5.4", nil)], nil),
      ([], nil),
    ]
    for item in cases {
      let session = HarnessSavedSession(
        id: "s1", seq: 1, kind: .codex, parentId: nil, agent: nil, agentSource: nil,
        model: "gpt-5.4", effort: "max", agentSessionId: "a1", entries: item.entries)
      XCTAssertEqual(
        HarnessStreamSessionSummary(saved: session).effort, item.effort, "\(item.entries)")
    }
  }
}
