import Foundation
import OrbeJobCore
import XCTest

extension Fixture {
  static let home = UUID(uuidString: "11111111-1111-1111-1111-111111111111")!

  /// 受け付ける前の実行。
  static func run(
    _ job: Fields, in workspace: UUID = home, calledBy caller: StepAddress? = nil
  ) throws -> JobRun {
    JobRun(
      id: UUID(), workspace: workspace, definition: try define(job), caller: caller,
      inputs: JobValues(triggerKind: caller == nil ? .manual : .subjob))
  }
}

/// ジョブを動かす側の代わり。できごとを伝えるたびに、始められるものをすべて始め、終わった実行を取り出しておく。
struct FakeJobRunner {
  private(set) var active = ActiveJobRuns()
  private var ended: [UUID: JobRun] = [:]
  private var now = Fixture.date("2026-06-19 09:00")
  private let capacities: [String: Int]
  /// 最後のできごとで始まったステップ。
  private(set) var started: [StepAddress] = []

  init(capacities: [String: Int] = [:]) { self.capacities = capacities }

  subscript(id: UUID) -> JobRun { active[id] ?? ended[id]! }

  func statuses(_ id: UUID) -> [String: JobRunStatus] { self[id].steps.mapValues(\.status) }

  /// 始められずに待っている理由。`step` が nil なら、始まる前の実行の理由。
  func cause(_ id: UUID, _ step: String? = nil) -> JobWait.Cause? {
    active.waits(capacities: capacities).first { $0.run == id && $0.step == step }?.cause
  }

  /// 待つ時間の上限が次に来るまでの秒数。
  var secondsToDeadline: TimeInterval? { active.nextWaitDeadline?.timeIntervalSince(now) }

  /// 受け付けられなければ false。
  mutating func submit(_ run: JobRun) -> Bool {
    let isAccepted = active.submit(run)
    if isAccepted { ended[run.id] = nil }
    proceed()
    return isAccepted
  }

  /// 自動で起動する。
  mutating func submitAutomatically(_ run: JobRun, waitsForPreviousRun: Bool) {
    active.submitAutomatically(run, waitsForPreviousRun: waitsForPreviousRun)
    proceed()
  }

  /// 受け付けられるジョブを起動する。
  mutating func start(
    _ job: Fields, file: StaticString = #filePath, line: UInt = #line
  ) throws -> UUID {
    let run = try Fixture.run(job)
    XCTAssertTrue(submit(run), "起動しない", file: file, line: line)
    return run.id
  }

  /// 始めた `subjob` のステップから、新しい実行を呼ぶ。
  mutating func call(_ job: Fields, from caller: StepAddress) throws -> UUID {
    let run = try Fixture.run(job, calledBy: caller)
    try call(run)
    return run.id
  }

  mutating func call(_ run: JobRun) throws {
    try active.call(run)
    ended[run.id] = nil
    proceed()
  }

  mutating func finish(
    _ id: UUID, _ step: String, _ status: StepOutcome = .succeeded, output: String? = nil
  ) {
    let exitCode = status == .succeeded ? 0 : 1
    active.update(id) {
      $0.finish(step, .init(status: status, exitCode: exitCode, output: output))
    }
    proceed()
  }

  /// 終わった実行は、操作で進め直すことになれば、もう一度受け付ける。
  mutating func operate(_ id: UUID, _ change: (inout JobRun) throws -> Void) throws {
    if active[id] != nil {
      try active.update(id, change)
      return proceed()
    }
    var run = self[id]
    try change(&run)
    if run.isEnded { ended[id] = run } else { XCTAssertTrue(submit(run), "受け付けられない") }
  }

  /// 呼んだ実行と呼ばれた実行も、まとめて中断する。
  mutating func cancelAll(reason: String) {
    active.cancel(reason: reason) { _ in true }
    proceed()
  }

  mutating func wait(_ seconds: TimeInterval) {
    now += seconds
    proceed()
  }

  private mutating func proceed() {
    started = active.startReady(capacities: capacities, now: now)
    for run in active.takeEnded() { ended[run.id] = run }
  }
}

extension XCTestCase {
  /// 操作が、理由を付けて拒否され、何も変えない。
  func assertRefused<Value: Equatable>(
    _ value: Value, _ message: String = "", file: StaticString = #filePath, line: UInt = #line,
    _ operation: (inout Value) throws -> Void
  ) {
    var changed = value
    XCTAssertThrowsError(try operation(&changed), message, file: file, line: line) {
      XCTAssertFalse(
        ($0 as? JobOperationError)?.reason.isEmpty ?? true, "\($0)", file: file, line: line)
    }
    XCTAssertEqual(changed, value, message, file: file, line: line)
  }
}
