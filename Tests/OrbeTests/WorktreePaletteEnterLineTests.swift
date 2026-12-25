import XCTest

@testable import Orbe

final class WorktreePaletteEnterLineTests: OrbeTestCase {

  func testSegmentsFollowTheTemplateOrder() {
    XCTAssertEqual(
      PaletteActionLine.segments("%1$@ を %3$@ から作り、%2$@ で開く", count: 3),
      [
        .slot(0), .literal(" を "), .slot(2), .literal(" から作り、"), .slot(1), .literal(" で開く"),
      ])
  }

  func testPositionBeyondTheValuesStaysAsWritten() {
    XCTAssertEqual(
      PaletteActionLine.segments("%1$@ と %2$@", count: 1),
      [.slot(0), .literal(" と "), .literal("%2$@")])
  }

  func testEveryTemplateUsesEachValueOnceInEveryLanguage() {
    let valueCounts: [(L10nKey, Int)] = [
      (.worktreePaletteEnterOpen, 2),
      (.worktreePaletteEnterMain, 2),
      (.worktreePaletteEnterResume, 2),
      (.worktreePaletteEnterCheckout, 2),
      (.worktreePaletteEnterCreate, 3),
      (.worktreePaletteEnterPullRequest, 3),
      (.worktreePaletteEnterQuickCreate, 2),
      (.worktreePaletteEnterPickBase, 0),
      (.worktreePaletteRailExec, 2),
      (.worktreePaletteFilterExec, 3),
      (.worktreePaletteBasePickEnter, 1),
    ]
    for (key, count) in valueCounts {
      for language in Language.allCases {
        let segments = PaletteActionLine.segments(L10n.string(key, language), count: count)
        let slots = segments.compactMap { segment -> Int? in
          if case .slot(let index) = segment { return index }
          return nil
        }
        XCTAssertEqual(slots.sorted(), Array(0..<count), "\(key) \(language)")
        let literals = segments.compactMap { segment -> String? in
          if case .literal(let text) = segment { return text }
          return nil
        }
        XCTAssertFalse(literals.contains { $0.contains("%") }, "\(key) \(language) に未解決の位置が残る")
      }
    }
  }
}
