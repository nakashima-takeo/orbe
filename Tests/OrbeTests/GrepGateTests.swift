import OrbeTestSupport
import XCTest

@testable import Orbe

final class GrepGateTests: OrbeTestCase {
  private final class Status: @unchecked Sendable {
    private let lock = NSLock()
    private var ended = false
    var isDone: Bool { lock.withLock { ended } }

    init(_ repo: TempGitRepo) {
      DispatchQueue.global().async { [self] in
        _ = repo.git(["status", "--porcelain"])
        lock.withLock { ended = true }
      }
    }
  }

  func testAGitArrivingAfterTheGateOpensIsNotStopped() throws {
    let repo = try TempGitRepo(name: "orbe-gate")
    let gate = try GrepGate(repo)
    defer { gate.close() }
    let early = Status(repo)
    gate.open()
    XCTAssertTrue(sleepUntil(10) { early.isDone }, "前提: 門で待っていた git が通る")

    let late = Status(repo)
    XCTAssertTrue(sleepUntil(10) { late.isDone }, "開いた後に門へ着いた git も止めない")
  }
}
