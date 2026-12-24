import Foundation
import XCTest

@testable import OrbeJobCore

final class EventTriggerStateTests: XCTestCase {
  private let start = Fixture.date("2026-06-01 12:00")

  private func rules(
    _ kind: String, _ fields: Fields = [:], concurrency: String = "skip"
  ) throws -> EventRules {
    let source: Fields =
      switch kind {
      case "watchCommand": ["shell": "ls", "intervalSeconds": 60, "on": "outputChanged"]
      default: ["event": "pushed"]
      }
    let trigger = Fixture.trigger("t", kind, source.merging(fields) { $1 })
    let job = try Fixture.define(
      Fixture.job(["triggers": [trigger], "concurrency": ["kind": concurrency]]))
    return try XCTUnwrap(
      EventRules(job.triggers[0], of: job, calendars: [:], localTimeZone: Fixture.tokyo))
  }

  private func event(
    _ seconds: TimeInterval, _ payload: JSONValue = .null,
    isDuringRun: Bool = false, mayBeOwnChange: Bool = false
  ) -> TriggerEvent {
    TriggerEvent(
      at: start + seconds, payload: payload, isDuringRun: isDuringRun,
      mayBeOwnChange: mayBeOwnChange)
  }

  func testEventsWithinTheDebounceLaunchOnceWithTheLastPayload() throws {
    let rules = try rules("customEvent", ["debounceSeconds": 2])
    var state = EventTriggerState()
    XCTAssertEqual(state.receive(event(0, .number(1)), by: rules), .pending)
    XCTAssertEqual(state.receive(event(1.5, .number(2)), by: rules), .pending)
    XCTAssertEqual(state.nextLaunch(by: rules, now: start + 1.5), start + 3.5)
    XCTAssertNil(state.launchPending(at: start + 3, by: rules, isBlocked: false))
    XCTAssertEqual(
      state.launchPending(at: start + 3.5, by: rules, isBlocked: false), .launched(.number(2)))
    XCTAssertNil(state.nextLaunch(by: rules, now: start + 4))
  }

  func testEndlessEventsLaunchWithinTenTimesTheDebounce() throws {
    let rules = try rules("customEvent", ["debounceSeconds": 2])
    var state = EventTriggerState()
    for second in 0..<30 { _ = state.receive(event(Double(second)), by: rules) }
    XCTAssertEqual(state.nextLaunch(by: rules, now: start), start + 20)
  }

  func testCooldownDelaysTheLaunchAndKeepsTheLastPayload() throws {
    let rules = try rules("customEvent", ["cooldownSeconds": 60])
    var state = EventTriggerState()
    _ = state.receive(event(0, .number(1)), by: rules)
    XCTAssertEqual(
      state.launchPending(at: start, by: rules, isBlocked: false), .launched(.number(1)))
    _ = state.receive(event(10, .number(2)), by: rules)
    _ = state.receive(event(20, .number(3)), by: rules)
    XCTAssertEqual(state.nextLaunch(by: rules, now: start + 20), start + 60)
    XCTAssertEqual(
      state.launchPending(at: start + 60, by: rules, isBlocked: false), .launched(.number(3)))
  }

  func testClockSetBackDoesNotExtendTheCooldown() throws {
    let rules = try rules("customEvent", ["cooldownSeconds": 60])
    var state = EventTriggerState(launchedAt: start + 3600)
    state.clamp(to: start)
    _ = state.receive(event(0), by: rules)
    XCTAssertEqual(state.nextLaunch(by: rules, now: start), start + 60)
  }

  func testEventsOutsideTheHoursAreDroppedButWaitingOnesOpenLater() throws {
    let rules = try rules(
      "customEvent", ["activeHours": ["from": "09:00", "to": "18:00"], "debounceSeconds": 60])
    var state = EventTriggerState()
    let evening = Fixture.date("2026-06-01 18:00")
    let closed = TriggerEvent(at: evening, payload: .null, isDuringRun: false)
    XCTAssertEqual(state.receive(closed, by: rules), .closed)
    let last = TriggerEvent(at: evening - 30, payload: .null, isDuringRun: false)
    XCTAssertEqual(state.receive(last, by: rules), .pending)
    let morning = Fixture.date("2026-06-02 09:00")
    XCTAssertEqual(state.nextLaunch(by: rules, now: evening), morning)
    XCTAssertNil(state.launchPending(at: evening + 60, by: rules, isBlocked: false))
    XCTAssertEqual(state.launchPending(at: morning, by: rules, isBlocked: false), .launched(.null))
  }

  /// まとめた後に確かめると、条件に合ったできごとが、後から来た合わないものに置き換わる。
  func testTheConditionIsCheckedPerEvent() throws {
    let rules = try rules("customEvent", ["when": "trigger.payload > 1", "debounceSeconds": 5])
    var state = EventTriggerState()
    XCTAssertEqual(state.receive(event(0, .number(2)), by: rules), .pending)
    XCTAssertEqual(state.receive(event(1, .number(1)), by: rules), .notMatched)
    XCTAssertEqual(
      state.launchPending(at: start + 5, by: rules, isBlocked: false), .launched(.number(2)))
    guard case .failed = state.receive(event(9, .string("x")), by: rules) else {
      return XCTFail("比べられない値を受け付けた")
    }
  }

  /// `interval` 秒おきのできごとで起動し続ける。止まるまでの起動の回数と、止まった理由を返す。
  private func launches(
    _ rules: EventRules, every interval: TimeInterval, isDuringRun: Bool = false,
    mayBeOwnChange: Bool = false, limit: Int = 300
  ) -> (Int, String?) {
    var state = EventTriggerState()
    for count in 0..<limit {
      let event = event(
        Double(count) * interval, isDuringRun: isDuringRun, mayBeOwnChange: mayBeOwnChange)
      _ = state.receive(event, by: rules)
      let due = state.nextLaunch(by: rules, now: event.at) ?? event.at
      guard case .launched = state.launchPending(at: due, by: rules, isBlocked: false) else {
        return (count, state.stop?.reason)
      }
    }
    return (limit, state.stop?.reason)
  }

  func testStopsAfterTooManyLaunches() throws {
    let custom = try rules("customEvent", concurrency: "queue")
    let watch = try rules("watchCommand", concurrency: "queue")
    let cooled = try rules("watchCommand", ["cooldownSeconds": 600], concurrency: "queue")
    func repeated(_ count: Int) -> String {
      "started \(count) times in a row because of changes made during its own runs"
    }

    let fast = launches(custom, every: 1)
    XCTAssertEqual(fast.0, 100)
    XCTAssertEqual(fast.1, "started 100 times in 10 minutes")
    XCTAssertEqual(launches(custom, every: 10, isDuringRun: true).0, 300)

    let slow = launches(watch, every: 300, mayBeOwnChange: true)
    XCTAssertEqual(slow.0, 12)
    XCTAssertEqual(slow.1, repeated(12))
    XCTAssertEqual(launches(watch, every: 10, mayBeOwnChange: true).1, repeated(100))
    XCTAssertEqual(launches(watch, every: 300).0, 300)
    // `cooldownSeconds` の明けを待って続くのは、利用者が決めた頻度。
    XCTAssertEqual(launches(cooled, every: 300, mayBeOwnChange: true).0, 300)
  }

  func testWatchCheckComparesWithTheLastSuccessfulOutput() throws {
    var state = EventTriggerState()
    func record(_ digest: String?, on condition: EventSource.WatchCondition) -> Bool {
      state.record(
        WatchCheck(at: start, succeeded: digest != nil, outputDigest: digest), on: condition)
    }
    XCTAssertEqual(
      ["a", "a", nil, "a", "b"].map { record($0, on: .outputChanged) },
      [false, false, false, false, true])
    state = EventTriggerState()
    XCTAssertEqual(
      ["a", "b", nil, nil, "b"].map { record($0, on: .succeeded) },
      [true, false, false, false, true])
  }

  /// `succeeded` では、0 以外の終了コードは「まだ条件に合わない」という結果なので、何回続いても問題ではない。
  func testOnlyLastingFailuresToKnowTheResultAreAProblem() {
    func problems(
      _ exitCodes: [Int?], on condition: EventSource.WatchCondition
    ) -> [[EventTriggerState.Problem]] {
      var state = EventTriggerState()
      return exitCodes.map { code in
        _ = state.record(WatchCheck(at: start, succeeded: false, exitCode: code), on: condition)
        return state.problems
      }
    }
    XCTAssertEqual(problems([1, nil, 1], on: .outputChanged), [[], [], [.check]])
    XCTAssertEqual(problems([1, 1, 1, nil], on: .succeeded), [[], [], [], []])
    XCTAssertEqual(problems([nil, 0, nil, 1], on: .succeeded), [[], [], [.check], []])
  }

  /// 入れ子が 64 段を超える付帯情報で起動すると、その実行を履歴から読み戻せない。
  func testAWatchPayloadNestedToTheLimitCanBeReadBack() throws {
    func payload(_ levels: Int) throws -> JSONValue? {
      let json = String(repeating: "[", count: levels) + String(repeating: "]", count: levels)
      return WatchCheck.payload(output: "", json: try JSONValue(json: Data(json.utf8)), exitCode: 0)
    }
    let deepest = try XCTUnwrap(payload(63))
    XCTAssertEqual(try JSONValue(json: Data(deepest.compactText.utf8)), deepest)
    XCTAssertNil(try payload(64))
  }

  func testNextCheckKeepsTheInterval() throws {
    let rules = try rules("watchCommand")
    var state = EventTriggerState()
    XCTAssertEqual(state.nextCheck(by: rules, now: start, isAfterRun: false), start)
    _ = state.record(WatchCheck(at: start, succeeded: true), on: .outputChanged)
    XCTAssertEqual(state.nextCheck(by: rules, now: start + 5, isAfterRun: false), start + 60)
    XCTAssertEqual(state.nextCheck(by: rules, now: start + 5, isAfterRun: true), start + 10)
    XCTAssertEqual(state.nextCheck(by: rules, now: start + 90, isAfterRun: false), start + 90)
  }
}
