import XCTest

@testable import Orbe

final class WorktreeProvisionalBranchNameTests: OrbeTestCase {
  private let tokyo: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Asia/Tokyo")!
    return calendar
  }()

  private var opened: Date {
    tokyo.date(from: DateComponents(year: 2026, month: 3, day: 5, hour: 9, minute: 7))!
  }

  func testNameAvoidsEveryNameTheCreateRowRejects() {
    assertName(rules(local: ["work/0305-0907"]), "work/0305-0907-2", "同名のローカルブランチ")
    assertName(
      rules(remote: [GitRemoteBranchRef(remote: "origin", branch: "work/0305-0907")]),
      "work/0305-0907-2", "同名のリモートブランチ")
    assertName(rules(local: ["work/0305-0907/sub"]), "work/0305-0907-2", "子になる名前のブランチ")
    assertName(rules(worktrees: ["/wt/work-0305-0907"]), "work/0305-0907-2", "作成先が既存の worktree")
    assertName(rules(local: ["work"]), "work-0305-0907", "親になる名前のブランチ")
    assertName(rules(local: ["work", "work-0305-0907"]), "work-0305-0907-2", "`work-…` も取られている")
  }

  func testNormalizedDestinationMustDependOnTheSlug() {
    for paths in [[], ["/wt/TOPIC"]] as [[String]] {
      let fixed = rules(worktrees: paths, template: "/wt/{slug}/../TOPIC")
      XCTAssertNil(WorktreeProvisionalBranchName.make(at: opened, rules: fixed, calendar: tokyo))
    }
    assertName(
      rules(
        local: ["work/0305-0907"], worktrees: ["/wt/work-0305-0907-2"],
        template: "/wt/{slug}/../{slug}"),
      "work/0305-0907-3", "正規化後に残るスラッグで連番を選択")
  }

  private func assertName(
    _ rules: WorktreeNewBranchRules, _ expected: String, _ label: String, line: UInt = #line
  ) {
    let name = WorktreeProvisionalBranchName.make(at: opened, rules: rules, calendar: tokyo)
    XCTAssertEqual(name, expected, label, line: line)
    XCTAssertTrue(rules.allows(expected), label, line: line)
  }

  private func rules(
    local: [String] = [], remote: [GitRemoteBranchRef] = [], worktrees: [String] = [],
    template: String = "/wt/{slug}"
  ) -> WorktreeNewBranchRules {
    WorktreeNewBranchRules(
      localBranches: local, remoteBranches: remote, remoteBranchesLanded: true,
      worktrees: worktrees.map { GitWorktree(path: $0, branch: nil, head: "1", isMain: false) },
      template: template, repoPath: "/repo")
  }
}
