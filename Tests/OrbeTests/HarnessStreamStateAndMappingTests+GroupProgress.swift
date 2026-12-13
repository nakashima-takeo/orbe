import Foundation
import XCTest

@testable import Orbe

/// `HarnessGroupTracker.GroupSnapshot` の不変条件と `HarnessStreamEntryMapper` の組進捗 3 規則を守る。
extension HarnessStreamStateAndMappingTests {
  /// `activeGroups(forParent:)` は親ごとの登録順・メンバー参加順を保ち、`reopenPendingIfGrouped` による
  /// 既報子の未報告戻しでも `reportedMemberCount / members.count` 不変条件を破らず、一括配送後に消去される。
  func testGroupTrackerSnapshotsPreserveOrderReportedCountAndReopenInvariant() {
    let tracker = HarnessGroupTracker()
    tracker.join(parentId: "s1", name: "g-alpha", childId: "s2")
    tracker.join(parentId: "s1", name: "g-alpha", childId: "s3")
    tracker.join(parentId: "s1", name: "g-beta", childId: "s4")
    tracker.join(parentId: "s2", name: "sub", childId: "s5")

    let initial = tracker.activeGroups(forParent: "s1")
    XCTAssertEqual(initial.map(\.name), ["g-alpha", "g-beta"], "登録順を維持する")
    XCTAssertEqual(initial[0].members, ["s2", "s3"], "メンバー参加順を維持する")
    XCTAssertEqual(initial[0].reportedMemberCount, 0)
    XCTAssertTrue(initial[0].isOpen)
    XCTAssertEqual(tracker.activeGroups(forParent: "s2").map(\.name), ["sub"])

    let d1 = HarnessDelivery(kind: .childDone, summary: "s2 完了", shown: "first", text: "first")
    _ = tracker.recordReport(childId: "s2", delivery: d1)
    let afterFirst = tracker.activeGroups(forParent: "s1")[0]
    XCTAssertEqual(afterFirst.reportedMemberCount, 1)
    XCTAssertEqual(afterFirst.pendingMembers, ["s3"])

    tracker.reopenPendingIfGrouped(childId: "s2")
    let afterReopen = tracker.activeGroups(forParent: "s1")[0]
    XCTAssertEqual(afterReopen.reportedMemberCount, 0, "再オープンで未報告に戻り 0/2 へ下がる")
    XCTAssertEqual(afterReopen.pendingMembers, ["s2", "s3"])

    let d2 = HarnessDelivery(kind: .childDone, summary: "s2 再完了", shown: "second", text: "second")
    _ = tracker.recordReport(childId: "s2", delivery: d2)
    let afterSecond = tracker.activeGroups(forParent: "s1")[0]
    XCTAssertEqual(
      afterSecond.reportedMemberCount, 1,
      "既報蓄積があっても reportedMemberCount は members.count を超えない")

    _ = tracker.closeOpenGroups(forParent: "s1")
    XCTAssertFalse(tracker.activeGroups(forParent: "s1")[0].isOpen)
    let d3 = HarnessDelivery(kind: .childDone, summary: "s3 完了", shown: "third", text: "third")
    _ = tracker.recordReport(childId: "s3", delivery: d3)
    XCTAssertEqual(tracker.activeGroups(forParent: "s1").map(\.name), ["g-beta"])

    tracker.join(parentId: "s1", name: "g-alpha", childId: "s6")
    let reused = tracker.activeGroups(forParent: "s1").last
    XCTAssertEqual(reused?.name, "g-alpha")
    XCTAssertEqual(reused?.members, ["s6"])
    XCTAssertEqual(reused?.reportedMemberCount, 0)
  }

  /// 組進捗規則 4.1 の 3 分岐（後続 `.groupDelivered` 完了済み／最新参加行×ライブ `GroupSnapshot` の
  /// 進捗 `X/Y`・保留・再オープン／過去ログまたは古い参加行の静的表示）を厳密に区別する。
  func testMapperGroupProgressDistinguishesDeliveredLivePendingHeldReopenAndHistorical() throws {
    let sessions = [
      makeSummary(id: "s1", seq: 1, parentId: nil, state: .working),
      makeSummary(id: "s2", seq: 2, parentId: "s1", role: "r1", state: .done),
      makeSummary(id: "s3", seq: 3, parentId: "s1", role: "r2", state: .working),
      makeSummary(id: "s4", seq: 4, parentId: "s1", role: "r3", state: .working),
    ]
    let entries = makeGroupProgressEntries()

    let liveSnapshot = HarnessGroupTracker.GroupSnapshot(
      parentId: "s1", name: "reviewers", isOpen: false,
      members: ["s2", "s3"], pendingMembers: ["s3"])
    let staleOldSnapshot = HarnessGroupTracker.GroupSnapshot(
      parentId: "s1", name: "old-group", isOpen: true,
      members: ["s3"], pendingMembers: ["s3"])
    let liveContext = makeMapperContext(
      sessions: sessions, activeGroups: [liveSnapshot, staleOldSnapshot])
    let liveItems = HarnessStreamEntryMapper.mapCommitted(entries, context: liveContext).items

    XCTAssertEqual(
      try unwrapLog(liveItems[0]).note,
      .joined(separator: " · ", [.formatString(.harnessLogNoteGroupDelivered, "reviewers")]),
      "後続に groupDelivered がある旧世代は同名組が再稼働中でも配送済みになる")
    XCTAssertEqual(
      try unwrapLog(liveItems[2]).note,
      .joined(separator: " · ", [.formatString(.harnessLogNoteGroupOnly, "old-group")]),
      "同一子の古い参加行にはライブ進捗を付けず静的組名のみにする")
    XCTAssertEqual(
      try unwrapLog(liveItems[3]).note,
      .joined(
        separator: " · ",
        [.formatString(.harnessLogNoteGroupHeld, "reviewers"), .key(.harnessLogNoteResumed)]),
      "ライブ組で既報の子は保留表示になる")
    XCTAssertEqual(
      try unwrapLog(liveItems[4]).note,
      .joined(
        separator: " · ",
        [
          .formatGroupProgress(.harnessLogNoteGroupProgress, "reviewers", 1, 2),
          .key(.harnessLogNoteResumed),
        ]),
      "ライブ組で未報告の子は reportedMemberCount / members.count を表示する")
    XCTAssertEqual(
      try unwrapLog(liveItems[5]).note,
      .joined(separator: " · ", [.formatString(.harnessLogNoteGroupOnly, "historical")]),
      "activeGroups に無い組は静かに組名のみ表示する")
    XCTAssertEqual(
      try unwrapLog(liveItems[6]).note,
      .joined(separator: " · ", [.formatString(.harnessLogNoteGroupOnly, "reviewers")]),
      "同名ライブ組に属さない過去子は members.contains ガードにより静的組名のみにする")

    try assertReopenedGroupProgress(entries: entries, sessions: sessions)
  }

  private func assertReopenedGroupProgress(
    entries: [HarnessEntry],
    sessions: [HarnessStreamSessionSummary]
  ) throws {
    // 実ランタイムどおり再オープン時に group: nil の .agentResumed が追記されても group != nil ガードで進捗を保つ。
    let reopenedEntries = entries + [.agentResumed(child: "s2", childKind: .claude, group: nil)]
    let reopenedSnapshot = HarnessGroupTracker.GroupSnapshot(
      parentId: "s1", name: "reviewers", isOpen: false,
      members: ["s2", "s3"], pendingMembers: ["s2", "s3"])
    let reopenedItems = HarnessStreamEntryMapper.mapCommitted(
      reopenedEntries,
      context: makeMapperContext(sessions: sessions, activeGroups: [reopenedSnapshot])
    ).items
    XCTAssertEqual(
      try unwrapLog(reopenedItems[3]).note,
      .joined(
        separator: " · ",
        [
          .formatGroupProgress(.harnessLogNoteGroupProgress, "reviewers", 0, 2),
          .key(.harnessLogNoteResumed),
        ]),
      "group: nil の .agentResumed 追記後も既報の保留表示から 0/2 進捗へ戻る")
    XCTAssertEqual(
      try unwrapLog(reopenedItems[7]).note,
      .joined(separator: " · ", [.key(.harnessLogNoteResumed)]),
      "group: nil の再オープン行自体は組注記を付けない")
  }

  private func makeGroupProgressEntries() -> [HarnessEntry] {
    [
      .agentStarted(
        HarnessAgentStartedEntry(
          child: "s2", childKind: .claude, role: "r1", roleSource: .user, skill: nil,
          group: "reviewers", model: nil, assigned: true)),
      .groupDelivered(group: "reviewers", children: ["s2"]),
      .agentStarted(
        HarnessAgentStartedEntry(
          child: "s3", childKind: .claude, role: "r2", roleSource: .user, skill: nil,
          group: "old-group", model: nil, assigned: true)),
      .agentResumed(child: "s2", childKind: .claude, group: "reviewers"),
      .agentResumed(child: "s3", childKind: .claude, group: "reviewers"),
      .agentStarted(
        HarnessAgentStartedEntry(
          child: "s4", childKind: .claude, role: "r3", roleSource: .user, skill: nil,
          group: "historical", model: nil, assigned: true)),
      .agentStarted(
        HarnessAgentStartedEntry(
          child: "s5", childKind: .claude, role: "r4", roleSource: .user, skill: nil,
          group: "reviewers", model: nil, assigned: true)),
    ]
  }
}
