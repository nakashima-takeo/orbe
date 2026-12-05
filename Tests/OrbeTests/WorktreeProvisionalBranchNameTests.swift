import XCTest

@testable import Orbe

/// 時刻から作る仮のブランチ名（`WorktreeProvisionalBranchName`）。壊れると、「新しいブランチで始める」が作成で
/// 必ず失敗する名前（既存のブランチ・親子になる名前・既存の worktree の作成先）を提示する。
final class WorktreeProvisionalBranchNameTests: OrbeTestCase {
  private let tokyo: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Asia/Tokyo")!
    return calendar
  }()

  /// 東京の 2026-03-05 09:07。
  private var opened: Date {
    tokyo.date(from: DateComponents(year: 2026, month: 3, day: 5, hour: 9, minute: 7))!
  }

  /// 名前は渡した暦での `work/MMDD-HHMM`。
  func testNameIsWorkWithMonthDayHourMinute() {
    XCTAssertEqual(
      WorktreeProvisionalBranchName.make(at: opened, rules: rules(), calendar: tokyo),
      "work/0305-0907")
  }

  /// 作れない名前を避けて、作れる名前を返す。`work` というブランチがあると `work/…` は親子になって作れないので、
  /// `work-…` にする。
  func testNameAvoidsEveryNameTheCreateRowRejects() {
    assertName(rules(local: ["work/0305-0907"]), "work/0305-0907-2", "同名のローカルブランチ")
    assertName(rules(remote: ["origin/work/0305-0907"]), "work/0305-0907-2", "同名のリモートブランチ")
    assertName(rules(local: ["work/0305-0907/sub"]), "work/0305-0907-2", "子になる名前のブランチ")
    assertName(rules(worktrees: ["/wt/work-0305-0907"]), "work/0305-0907-2", "作成先が既存の worktree")
    assertName(rules(local: ["work"]), "work-0305-0907", "親になる名前のブランチ")
    assertName(rules(local: ["work", "work-0305-0907"]), "work-0305-0907-2", "`work-…` も取られている")
  }

  private func assertName(
    _ rules: WorktreeNewBranchRules, _ expected: String, _ label: String, line: UInt = #line
  ) {
    let name = WorktreeProvisionalBranchName.make(at: opened, rules: rules, calendar: tokyo)
    XCTAssertEqual(name, expected, label, line: line)
    XCTAssertTrue(rules.allows(name), label, line: line)
  }

  private func rules(local: [String] = [], remote: [String] = [], worktrees: [String] = [])
    -> WorktreeNewBranchRules
  {
    WorktreeNewBranchRules(
      localBranches: local, remoteBranches: remote, remoteBranchesLanded: true,
      worktreePaths: worktrees, template: "/wt/{slug}", repoPath: "/repo")
  }
}
