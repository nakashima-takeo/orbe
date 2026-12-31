import OrbeJobCore
import XCTest

@testable import Orbe

@MainActor
final class JobStateTests: OrbeTestCase {
  private static let base = JobStoreTests.base
  private static let wait = wait(since: base)

  private static func wait(since: Date) -> ConversationWait {
    ConversationWait(
      conversation: UUID(), run: UUID(), job: JobStoreTests.key("job"), name: "job",
      notify: .onFailure, since: since)
  }

  private func state(
    isEnabled: Bool = true, wait: ConversationWait? = nil,
    problems: [EventTriggerState.DatedProblem] = [], heldSince: Date? = nil,
    runningSince: Date? = nil, failedAt: Date? = nil
  ) -> JobState {
    JobState(
      isEnabled: isEnabled, wait: wait, problems: problems, heldSince: heldSince,
      runningSince: runningSince, failedAt: failedAt)
  }

  func testTheFirstApplicableStateIsShown() {
    let base = Self.base
    let condition = EventTriggerState.Problem.condition(reason: "cannot compare")
    func check(failingSince since: Date) -> WatchCheck {
      WatchCheck(at: base, folder: "/a", succeeded: false, failures: 3, problemSince: since)
    }
    let triggers = [
      EventTriggerState(
        conditionError: .init(at: base - 30, reason: "cannot compare"),
        lastCheck: check(failingSince: base - 20)),
      EventTriggerState(lastCheck: check(failingSince: base - 25)),
      EventTriggerState(stop: .init(at: base - 10, reason: "stopped")),
    ]
    let problems = triggers.flatMap(\.datedProblems)
    let (held, running, failed) = (base - 4, base - 5, base - 3)
    XCTAssertEqual(
      state(
        wait: Self.wait, problems: problems, heldSince: held, runningSince: running,
        failedAt: failed),
      .waiting(Self.wait))
    XCTAssertEqual(
      state(problems: problems, heldSince: held, runningSince: running, failedAt: failed),
      .problem(.stopped, since: base - 10))
    XCTAssertEqual(
      state(problems: problems.filter { $0.problem != .stopped }, runningSince: running),
      .problem(.check, since: base - 25))
    XCTAssertEqual(
      state(problems: problems.filter { $0.problem == condition }, heldSince: held),
      .problem(condition, since: base - 30))
    XCTAssertEqual(
      state(heldSince: held, runningSince: running, failedAt: failed), .held(since: held))
    XCTAssertEqual(state(runningSince: running, failedAt: failed), .running(since: running))
    XCTAssertEqual(state(failedAt: failed), .failed(at: failed))
    XCTAssertEqual(state(), .idle)
  }

  func testADisabledJobShowsOnlyWhatIsStillGoingOn() {
    let (running, failed) = (Self.base - 5, Self.base - 3)
    XCTAssertEqual(state(isEnabled: false, wait: Self.wait), .waiting(Self.wait))
    XCTAssertEqual(state(isEnabled: false, heldSince: running), .held(since: running))
    XCTAssertEqual(
      state(isEnabled: false, runningSince: running, failedAt: failed), .running(since: running))
    XCTAssertEqual(state(isEnabled: false, failedAt: failed), .disabled)
  }

  func testTheSummaryNamesTheMostUrgentState() {
    let (failed, running) = (JobState.failed(at: Self.base), JobState.running(since: Self.base))
    let problem = JobState.problem(.check, since: Self.base)
    let cases: [([JobState], JobSummary?)] = [
      ([], nil), ([.disabled], .disabled), ([.disabled, .idle], .idle),
      ([.idle, running], .running), ([.idle, .waiting(Self.wait)], .running),
      ([.idle, .held(since: Self.base)], .running),
      ([.waiting(Self.wait), running, failed], .failed), ([.idle, problem], .failed),
    ]
    for (states, expected) in cases { XCTAssertEqual(JobSummary(states), expected, "\(states)") }
  }

  func testJobsAreListedByUrgencyThenTimeThenName() {
    let base = Self.base
    func job(
      _ name: String, _ state: JobState, next: Date? = nil, last: Date? = nil, id: String? = nil
    ) -> ListedJob {
      ListedJob(
        key: JobStoreTests.key(id ?? name), name: name, state: state, nextStart: next,
        lastEnd: last)
    }
    let older = Self.wait(since: base - 60)
    let expected = [
      job("z", .waiting(Self.wait)), job("a", .waiting(older)),
      job("z", .failed(at: base)), job("m", .problem(.stopped, since: base - 10)),
      job("a", .failed(at: base - 20)),
      job("z", .held(since: base - 5)), job("a", .held(since: base - 90)),
      job("z", .running(since: base)), job("a", .running(since: base - 60)),
      job("z", .idle, next: base + 60, last: base - 90),
      job("a", .idle, next: base + 120, last: base - 90),
      job("b", .idle, next: base + 120, last: base - 60),
      job("z", .idle, last: base - 60), job("a", .idle, last: base - 90),
      job("a", .idle, id: "1"), job("a", .idle, id: "2"), job("b", .idle, id: "0"),
      job("a", .disabled), job("z", .disabled),
    ]
    XCTAssertEqual(expected.reversed().sorted(), expected)
  }
}
