import OrbeJobCore
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 利用者への知らせと、開く会話の選び方。
extension JobRunnerTests {
  private typealias Support = HarnessEngineTestSupport

  /// 知らせるかどうかは、最初に起動したジョブの `notify` で決まる。
  /// 呼ばれたジョブの `notify` では、増えも減りもしない。
  func testNoticesFollowTheNotifySettingOfTheOutermostJob() throws {
    try Support.stageBundledOrbeMcp()
    openRunner()
    let noticed = recordNotices()
    let cases = [
      ("none", []), ("onFailure", ["確認待ち parent", "失敗 parent"]), ("waitingOnly", ["確認待ち parent"]),
      ("always", ["確認待ち parent", "失敗 parent"]),
    ]
    for (notify, failed) in cases {
      let child: JobFields = ["notify": notify == "always" ? "none" : "always"]
      let parent: JobFields = ["notify": notify]
      try register(
        "child", child,
        steps: [
          Self.agent("a", "!permission deploy"), Self.shell("b", "false", ["dependsOn": ["a"]]),
        ])
      try register("parent", parent, steps: [Self.subjob("s", "child")])
      let id = try start("parent")
      let hub = try conversation()
      awaitStatus(.waitingInput, id)
      try allow(hub)
      XCTAssertEqual(try ended(id).status, .failed)
      XCTAssertEqual(noticed.take(), failed, notify)

      try register("child", child, steps: [Self.shell("a", "true")])
      XCTAssertEqual(try ended(start("parent")).status, .succeeded)
      XCTAssertEqual(noticed.take(), notify == "always" ? ["完了 parent"] : [], notify)

      try register("child", child, steps: [Self.shell("a", "sleep 30")])
      let cancelled = try start("parent")
      try runner.cancel(cancelled)
      XCTAssertEqual(try ended(cancelled).status, .cancelled)
      XCTAssertEqual(noticed.take(), [], "中断は知らせない: \(notify)")
    }
  }

  /// 確認待ちになるたびに、1 回ずつ知らせる。
  /// 結果は、保存できるまで知らせず、保存し直しても 1 回だけ知らせる。
  func testEveryWaitAndTheSavedResultAreNoticedOnce() throws {
    try Support.stageBundledOrbeMcp()
    openRunner(isTimed: true)
    let noticed = recordNotices()
    var endedWaits: [ConversationWait] = []
    runner.onWaitEnded = { endedWaits.append($0) }
    try register(
      "job", ["notify": "always"],
      steps: [Self.agent("a", "!permission first\n!permission second")])
    let id = try start("job")
    let hub = try conversation()
    pumpMain(until: { noticed.notices.count == 1 }, timeout: 20, "1 回目を知らせない")
    let first = try XCTUnwrap(runner.longestWaitNotice?.wait)

    try allow(hub)

    pumpMain(until: { noticed.notices.count == 2 }, "2 回目を知らせない")
    XCTAssertEqual(endedWaits, [first])
    let second = try XCTUnwrap(runner.longestWaitNotice?.wait)
    XCTAssertNotEqual(second, first)

    try blockSaving()
    try allow(hub)
    pumpMain(until: { runner.conversations.isEmpty }, timeout: 20, "会話が終わらない")
    XCTAssertEqual(endedWaits, [first, second])
    XCTAssertNil(runner.longestWaitNotice)
    XCTAssertEqual(noticed.take(), ["確認待ち job", "確認待ち job"], "保存できていない結果を知らせた")
    try unblockSaving()
    try pass(10, "保存のやり直し")
    XCTAssertEqual(try ended(id).status, .succeeded)
    XCTAssertEqual(noticed.take(), ["完了 job"])
  }

  /// 呼んだ先も含めて、確認待ち・失敗したステップ・最後に終わったものの順に選ぶ。
  func testTheConversationThatNeedsTheUserMostComesFirst() throws {
    try Support.stageBundledOrbeMcp()
    openRunner()
    try register("child", steps: [Self.agent("waiting", "!permission deploy")])
    let afterDone: JobFields = ["dependsOn": ["done"]]
    try register(
      "job",
      steps: [
        Self.agent("done", "!say x"), Self.agent("failed", "!stop refusal", afterDone),
        Self.subjob("s", "child", afterDone),
      ])
    func steps(_ step: String? = nil) throws -> [String] {
      try runner.conversationsToOpen(of: id, step: step).map(\.step.step)
    }
    let id = try start("job")
    pumpMain(
      until: { runner.longestWaitNotice != nil && runner.runs[id]?.statuses["failed"] == .failed },
      timeout: 20, "前提: 確認待ちと失敗がそろう")

    XCTAssertEqual(try steps(), ["waiting", "failed", "done"])
    XCTAssertEqual(try steps("done"), ["done"])

    try allow(XCTUnwrap(harness.hubRegistry.activeHubs.first))
    _ = try ended(id)
    XCTAssertEqual(try steps(), ["failed", "waiting", "done"])
    XCTAssertEqual(try steps("s"), ["waiting"])
    XCTAssertThrowsError(try steps("none"))
  }

  private func allow(_ hub: HarnessHub) throws {
    let inquiry = try XCTUnwrap(hub.currentInquiry)
    try hub.answer(inquiryId: inquiry.id, with: .permission(optionId: "allow"))
  }

  private func recordNotices() -> NoticeRecord {
    let record = NoticeRecord()
    runner.onNotice = { notice in
      let event =
        switch notice.event {
        case .waitingInput: "確認待ち"
        case .failed: "失敗"
        case .succeeded: "完了"
        }
      record.notices.append("\(event) \(notice.name)")
    }
    return record
  }
}

private final class NoticeRecord {
  var notices: [String] = []

  func take() -> [String] {
    defer { notices = [] }
    return notices
  }
}
