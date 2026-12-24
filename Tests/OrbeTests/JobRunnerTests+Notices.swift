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
      XCTAssertEqual(runner.waitNotices.first?.name, failed.isEmpty ? nil : "parent", notify)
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
  /// 確認待ちも結果も、保存できるまで知らせず、保存し直しても 1 回だけ知らせる。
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
    try blockSaving()
    pumpMain(
      until: { runner.conversations.first?.wait != nil }, timeout: 20, "前提: 確認待ちになる")
    XCTAssertEqual(noticed.notices, [], "保存できていない確認待ちを知らせた")
    try unblockSaving()
    try pass(10, "保存のやり直し")
    pumpMain(until: { noticed.notices.count == 1 }, "1 回目を知らせない")
    let first = try XCTUnwrap(runner.waitNotices.first?.wait)

    try allow(hub)

    pumpMain(until: { noticed.notices.count == 2 }, "2 回目を知らせない")
    XCTAssertEqual(endedWaits, [first])
    let second = try XCTUnwrap(runner.waitNotices.first?.wait)
    XCTAssertNotEqual(second, first)

    try blockSaving()
    try allow(hub)
    pumpMain(until: { runner.conversations.isEmpty }, timeout: 20, "会話が終わらない")
    XCTAssertEqual(endedWaits, [first, second])
    XCTAssertNil(runner.waitNotices.first)
    XCTAssertEqual(noticed.take(), ["確認待ち job", "確認待ち job"], "保存できていない結果を知らせた")
    try unblockSaving()
    try pass(10, "保存のやり直し")
    XCTAssertEqual(try ended(id).status, .succeeded)
    XCTAssertEqual(noticed.take(), ["完了 job"])
  }

  /// Orbe を開き直しても、前に知らせたことは繰り返さず、閉じたために中断になった実行も知らせない。
  /// 開き直した後に動き出した実行のことは知らせる。
  func testReopeningNoticesOnlyWhatHappensAfterward() throws {
    try Support.stageBundledOrbeMcp()
    openRunner()
    let before = recordNotices()
    try register("failing", steps: [Self.shell("a", "false")])
    try register(
      "asking", ["concurrency": ["kind": "queue"]], steps: [Self.agent("a", "!permission deploy")])
    _ = try ended(start("failing"))
    let (interrupted, queued) = (try start("asking"), try start("asking"))
    awaitStatus(.waitingInput, interrupted)
    XCTAssertEqual(before.take(), ["失敗 failing", "確認待ち asking"])
    runner.closeAndStop()
    pumpMain(until: { runner.isIdle }, timeout: 20, "前提: 会話が止まる")

    launchRunner { Date() }
    let after = recordNotices()
    awaitStatus(.waitingInput, queued)

    XCTAssertEqual(try stored(interrupted).status, .cancelled)
    XCTAssertNotNil(
      try stored(interrupted).steps["a"]?.state.result?.conversation, "中断したステップの会話が残らない")
    XCTAssertEqual(before.notices + after.notices, ["確認待ち asking"])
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
      until: { runner.waitNotices.first != nil && runner.runs[id]?.statuses["failed"] == .failed },
      timeout: 20, "前提: 確認待ちと失敗がそろう")

    XCTAssertEqual(try steps(), ["waiting", "failed", "done"])
    XCTAssertEqual(try steps("done"), ["done"])

    try allow(XCTUnwrap(harness.hubRegistry.activeHubs.first))
    _ = try ended(id)
    XCTAssertEqual(try steps(), ["failed", "waiting", "done"])
    XCTAssertEqual(try steps("s"), ["waiting"])
    XCTAssertThrowsError(try steps("none"))
  }

  /// 確認待ちが 2 つあるときは、受け付けた順ではなく、待ち始めた順に並べる。
  func testTheLongestWaitComesFirst() throws {
    try Support.stageBundledOrbeMcp()
    openRunner()
    try register(
      "job",
      steps: [
        Self.agent("again", "!permission first\n!permission second"),
        Self.agent("longest", "!permission deploy"),
      ])
    let id = try start("job")
    pumpMain(until: { runner.waitNotices.count == 2 }, timeout: 20, "前提: 確認待ちがそろう")
    let again = try XCTUnwrap(runner.conversations.first)
    XCTAssertEqual(again.address.step, "again", "前提: 先に受け付けている")
    let first = again.wait

    try allow(XCTUnwrap(again.hub))
    pumpMain(
      until: { again.wait != nil && again.wait != first && runner.waitNotices.count == 2 },
      timeout: 20, "前提: もう一度確認待ちになる")

    XCTAssertEqual(
      try runner.conversationsToOpen(of: id).map(\.step.step), ["longest", "again"])
    XCTAssertEqual(
      runner.waitNotices.map(\.wait),
      ["longest", "again"].map { step in
        runner.conversations.first { $0.address.step == step }?.wait
      })
  }

  /// 成功で完了した実行では、許した失敗の会話を先に開かない。失敗した実行と、ステップを指定したときは先に開く。
  func testAnAllowedFailureDoesNotComeFirstInACompletedRun() throws {
    try Support.stageBundledOrbeMcp()
    openRunner()
    let last = Self.agent("last", "!say x", ["dependsOn": ["allowed"], "on": "failed"])
    let steps = [Self.agent("allowed", "!stop refusal", ["allowFailure": true]), last]
    try register("child", steps: steps)
    try register("completed", steps: steps)
    try register(
      "failed", steps: steps + [Self.shell("c", "false", ["dependsOn": ["last"]])])
    try register(
      "parent",
      steps: [
        Self.subjob("s", "failed", ["allowFailure": true]),
        Self.subjob("t", "child", ["dependsOn": ["s"], "on": "failed"]),
      ])
    func opened(_ job: String, step: String? = nil) throws -> [String] {
      let run = try ended(start(job))
      XCTAssertEqual(run.status, job == "failed" ? .failed : .succeeded, job)
      return try runner.conversationsToOpen(of: run.id, step: step).map(\.step.step)
    }

    XCTAssertEqual(try opened("completed"), ["last", "allowed"])
    XCTAssertEqual(try opened("failed"), ["allowed", "last"])
    XCTAssertEqual(try opened("parent"), ["last", "allowed", "last", "allowed"])
    XCTAssertEqual(try opened("parent", step: "s"), ["allowed", "last"])
  }

  func allow(_ hub: HarnessHub) throws {
    let inquiry = try XCTUnwrap(hub.currentInquiry)
    try hub.answer(inquiryId: inquiry.id, with: .permission(optionId: "allow"))
  }

  func recordNotices() -> NoticeRecord {
    let record = NoticeRecord()
    runner.onNotice = { notice in
      let event =
        switch notice.event {
        case .waitingInput: "確認待ち"
        case .failed: "失敗"
        case .succeeded: "完了"
        case .triggerProblem(.stopped, _): "起動停止"
        case .triggerProblem(.check, _): "監視失敗"
        case .triggerProblem(.condition, _): "条件の誤り"
        }
      record.notices.append("\(event) \(notice.name)")
    }
    return record
  }
}

final class NoticeRecord {
  var notices: [String] = []

  func take() -> [String] {
    defer { notices = [] }
    return notices
  }
}
