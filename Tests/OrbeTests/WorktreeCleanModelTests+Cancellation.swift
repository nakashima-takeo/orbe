import XCTest

@testable import Orbe

@MainActor
extension WorktreeCleanModelTests {
  private final class CancellationProbe: GitCancellable {
    private(set) var count = 0
    func cancel() { count += 1 }
  }

  private func assertRun(
    _ model: WorktreeCleanModel, _ state: CleanCancelState, queued: Set<Int> = [], settled: Bool,
    file: StaticString = #filePath, line: UInt = #line
  ) {
    XCTAssertEqual(model.run?.queuedIndices, queued, file: file, line: line)
    XCTAssertEqual(model.run?.isSettled, settled, file: file, line: line)
    XCTAssertEqual(model.run?.cancelState, state, file: file, line: line)
    XCTAssertEqual(model.cancelState, state, file: file, line: line)
    XCTAssertEqual(model.run?.cancelRequested, model.runToken?.isCancelled, file: file, line: line)
  }

  func testEmptyQueueSettlesOnlyWhenNoRowsArePending() throws {
    let model = makeModel()
    let request = try XCTUnwrap(model.requests().first)
    let pending = CleanRun(requests: [request], states: [.pending])
    XCTAssertFalse(pending.isSettled)

    model.beginRun([])
    assertRun(model, .unavailable, settled: true)
    model.cancelRun()
    XCTAssertEqual(model.runToken?.isCancelled, false)
  }

  func testSingleDeletionCanBeCancelledOnlyBeforeItStarts() throws {
    let model = makeModel()
    XCTAssertEqual(model.cancelState, .unavailable)
    let request = try XCTUnwrap(model.requests().first)
    model.beginRun([request])
    assertRun(model, .available, queued: [0], settled: false)
    model.cancelRun()
    assertRun(model, .accepted, settled: true)
    XCTAssertEqual(model.run?.states, [.skipped])
    model.endRun()
    XCTAssertEqual(model.cancelState, .unavailable)

    let token = model.beginRun([request])
    model.markRunning(path: request.path)
    assertRun(model, .unavailable, settled: false)
    let running = model.run
    model.cancelRun()
    XCTAssertEqual(model.run, running)
    XCTAssertFalse(token.isCancelled)
  }

  func testSingleRetryExcludesOtherFailuresFromTheQueue() {
    let model = makeModel()
    model.beginRun(model.requests())
    let failure = CleanFailure(step: .worktree, log: "fatal: locked")
    model.markFinished(path: "/wt/safe-a", outcome: .failed(failure))
    model.markFinished(path: "/wt/safe-b", outcome: .failed(failure))
    assertRun(model, .unavailable, settled: true)
    model.markLanded()

    XCTAssertEqual(model.retryRequests(path: "/wt/safe-b").map(\.path), ["/wt/safe-b"])
    XCTAssertEqual(model.run?.states, [.failed(failure), .failed(failure)])
    assertRun(model, .available, queued: [1], settled: false)
    model.markRunning(path: "/wt/safe-b")
    assertRun(model, .unavailable, settled: false)
    model.cancelRun()
    XCTAssertEqual(model.runToken?.isCancelled, false)
    XCTAssertEqual(model.run?.states, [.failed(failure), .running])
  }

  func testLastRowAndLandingRejectCancellationOnInitialRunAndRetry() {
    let model = makeModel()
    let requests = model.requests()
    let failure = CleanFailure(step: .dirty, log: "")
    model.beginRun(requests)
    for retry in [false, true] {
      if retry { XCTAssertEqual(model.retryRequests(), requests) }
      assertRun(model, .available, queued: [0, 1], settled: false)
      model.markRunning(path: "/wt/safe-a")
      assertRun(model, .available, queued: [1], settled: false)
      model.markFinished(path: "/wt/safe-a", outcome: .failed(failure))
      assertRun(model, .available, queued: [1], settled: false)
      model.markRunning(path: "/wt/safe-b")
      assertRun(model, .unavailable, settled: false)
      model.cancelRun()
      XCTAssertEqual(model.runToken?.isCancelled, false)
      model.markFinished(path: "/wt/safe-b", outcome: .failed(failure))
      assertRun(model, .unavailable, settled: true)
      XCTAssertEqual(model.phase, .deleting)
      let completed = model.run
      model.cancelRun()
      XCTAssertEqual(model.run, completed)
      XCTAssertEqual(model.runToken?.isCancelled, false)
      model.markLanded()
      XCTAssertEqual(model.phase, .failed)
      assertRun(model, .unavailable, settled: true)
    }
  }

  func testCancellationIsAcceptedOnceAndRemainsVisibleUntilLanding() throws {
    let model = makeModel()
    model.toggle(at: "/wt/caution")
    model.beginRun(model.requests())
    let failure = CleanFailure(step: .worktree, log: "fatal: locked")
    model.markFinished(path: "/wt/safe-a", outcome: .failed(failure))
    model.markRunning(path: "/wt/safe-b")
    assertRun(model, .available, queued: [2], settled: false)
    try cancelAndLand(model, running: "/wt/safe-b", failure: failure)
    XCTAssertEqual(model.run?.states.last, .skipped)

    XCTAssertEqual(model.retryRequests().map(\.path), ["/wt/safe-a", "/wt/safe-b"])
    assertRun(model, .available, queued: [0, 1], settled: false)
    model.markRunning(path: "/wt/safe-a")
    assertRun(model, .available, queued: [1], settled: false)
    try cancelAndLand(model, running: "/wt/safe-a", failure: failure)
    XCTAssertEqual(model.run?.states, [.failed(failure), .failed(failure), .skipped])
  }

  private func cancelAndLand(
    _ model: WorktreeCleanModel, running path: String, failure: CleanFailure
  ) throws {
    let token = try XCTUnwrap(model.runToken)
    let probe = CancellationProbe()
    XCTAssertTrue(token.waiting.attach(probe))
    model.cancelRun()
    assertRun(model, .accepted, settled: false)
    XCTAssertTrue(token.isCancelled)
    let accepted = model.run
    model.cancelRun()
    XCTAssertEqual(model.run, accepted)
    model.markFinished(path: path, outcome: .failed(failure))
    assertRun(model, .accepted, settled: true)
    XCTAssertEqual(model.phase, .deleting)
    model.cancelRun()
    XCTAssertEqual(probe.count, 1)
    model.markLanded()
    XCTAssertEqual(model.phase, .failed)
    XCTAssertEqual(model.run?.cancelRequested, true)
    assertRun(model, .unavailable, settled: true)
  }
}
