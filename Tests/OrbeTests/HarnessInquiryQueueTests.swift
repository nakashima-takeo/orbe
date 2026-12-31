import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class HarnessInquiryQueueTests: OrbeTestCase {
  private lazy var queue = HarnessInquiryQueue()
  private var changes: [HarnessInquiryQueue.Change] = []

  private func enqueuePermission(
    session: String = "s1", in queue: HarnessInquiryQueue? = nil
  ) throws -> (id: String, outcome: Task<HarnessACPPermissionOutcome, Never>) {
    let queue = queue ?? self.queue
    let count = queue.items.count
    let outcome = Task { @MainActor in
      await queue.enqueuePermission(
        sessionId: session,
        inquiry: .init(
          toolCallId: "t1", title: "run",
          options: [HarnessACPPermissionOption(optionId: "allow", name: "Allow", kind: .allowOnce)]
        ), onChanged: {})
    }
    pumpMain(until: { queue.items.count == count + 1 }, "許可が待ち行列に入らない")
    return (try XCTUnwrap(queue.items.last).id, outcome)
  }

  private func enqueueQuestion(session: String = "s1") throws -> String {
    _ = queue.enqueueQuestion(
      sessionId: session,
      questions: [.init(question: "q", header: "h", options: [], multiSelect: false)],
      onAnswer: { _ in })
    return try XCTUnwrap(queue.items.last).id
  }

  private func result(
    of outcome: Task<HarnessACPPermissionOutcome, Never>
  ) throws -> HarnessACPPermissionOutcome {
    try HarnessEngineTestSupport.awaitMain { await outcome.value }
  }

  func testAnInvalidAnswerLeavesTheInquiryWaiting() throws {
    let permission = try enqueuePermission()
    let question = try enqueueQuestion()
    queue.onChange = { self.changes.append($0) }
    let cases = [
      (
        "missing", HarnessInquiryAnswer.permission(optionId: "allow"),
        HarnessHubError.inquiryNotFound
      ),
      (permission.id, .question(answers: ["x"]), .inquiryAnswerTypeMismatch),
      (permission.id, .permission(optionId: "nope"), .invalidPermissionOption(optionId: "nope")),
      (question, .question(answers: []), .invalidQuestionAnswerCount(expected: 1, actual: 0)),
    ]
    for (id, answer, error) in cases {
      XCTAssertThrowsError(try queue.answer(id: id, with: answer)) {
        XCTAssertEqual($0 as? HarnessHubError, error)
      }
    }
    XCTAssertEqual(queue.items.map(\.id), [permission.id, question])
    XCTAssertEqual(changes, [])

    try queue.answer(id: permission.id, with: .permission(optionId: "allow"))
    XCTAssertEqual(try result(of: permission.outcome), .selected(optionId: "allow"))
    XCTAssertEqual(changes, [.ended(ids: [permission.id], .answered)])
  }

  func testEveryWayOutTellsHowItEnded() throws {
    queue.onChange = { self.changes.append($0) }
    let withdrawn = try enqueuePermission()
    let drained = try enqueuePermission(session: "s2")
    let stopped = try enqueuePermission(session: "s3")
    let asked = try enqueueQuestion()
    let closed = try enqueueQuestion()
    XCTAssertEqual(changes, Array(repeating: .raised, count: 5))
    changes = []

    withdrawn.outcome.cancel()
    XCTAssertEqual(try result(of: withdrawn.outcome), .cancelled)
    let resolved = queue.drainResolvablePermissions(
      excludingSessionIds: ["s3"], ending: .answered, selectOption: { $0.first?.optionId })
    for permission in resolved {
      permission.continuation.resume(returning: .selected(optionId: permission.optionId))
    }
    XCTAssertEqual(try result(of: drained.outcome), .selected(optionId: "allow"))
    XCTAssertTrue(queue.close(forSessions: ["s3"], ending: .agentEnded))
    XCTAssertEqual(try result(of: stopped.outcome), .cancelled)
    try queue.answer(id: asked, with: .question(answers: ["x"]))
    XCTAssertTrue(queue.closeAll(ending: .closed))
    XCTAssertFalse(queue.closeAll(ending: .closed))

    XCTAssertEqual(
      changes,
      [
        .ended(ids: [withdrawn.id], .agentEnded), .ended(ids: [drained.id], .answered),
        .ended(ids: [stopped.id], .agentEnded), .ended(ids: [asked], .answered),
        .ended(ids: [closed], .closed),
      ])
    XCTAssertTrue(queue.isEmpty)
  }

  func testIdsAreNeverReusedWhileQuestionsKeepTheirNumbers() throws {
    let reopened = HarnessInquiryQueue()
    let ids = [try enqueuePermission().id, try enqueuePermission(in: reopened).id]
    XCTAssertEqual(Set(ids).count, 2)
    reopened.restoreQuestionSequence(3)
    XCTAssertEqual(
      reopened.enqueueQuestion(sessionId: "s1", questions: [], onAnswer: { _ in }), "q4")
    XCTAssertEqual(reopened.items.map(\.questionNumber), [nil, "q4"])
    queue.closeAll(ending: .closed)
    reopened.closeAll(ending: .closed)
  }

  func testAPermissionCancelledBeforeItIsRaisedIsNotAnnounced() {
    queue.onChange = { self.changes.append($0) }
    let gate = AsyncGate()
    let queue = queue
    var notified = false
    let cancelled = Task { @MainActor in
      _ = await gate.wait(resumeOnCancel: true)
      return await queue.enqueuePermission(
        sessionId: "s1", inquiry: .init(toolCallId: "t2", title: "run", options: []),
        onChanged: { notified = true })
    }
    pumpMain(until: { gate.hasEntered }, "登録の前で待たない")
    cancelled.cancel()
    XCTAssertEqual(try result(of: cancelled), .cancelled)
    XCTAssertTrue(queue.isEmpty)
    XCTAssertFalse(notified)
    XCTAssertEqual(changes, [])
  }
}
