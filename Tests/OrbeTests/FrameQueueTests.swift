import OrbeTerminalWire
import XCTest

@testable import OrbeTerminalHost

final class FrameQueueTests: OrbeTestCase {
  private let start = ContinuousClock.now

  func testAnAdditionalScreenDropsOutputOlderThanOneSecondAndKeepsTheRest() {
    var queue = FrameQueue()
    queue.limit = .additional
    queue.append([frame(1)], as: .backlog, at: start)
    queue.append([frame(2)], as: .reply, at: start)

    XCTAssertFalse(queue.dropExcessBacklog(at: start + .seconds(1)))
    XCTAssertTrue(queue.dropExcessBacklog(at: start + .milliseconds(1001)))
    XCTAssertEqual(queue.popFirst()?.frame, frame(2))
    XCTAssertNil(queue.popFirst())
  }

  func testTheAgeOfOutputIsCountedFromTheEndOfTheScreen() {
    var queue = FrameQueue()
    queue.limit = .additional
    queue.append([frame(1), frame(2)], as: .screen, at: start)
    queue.append([frame(3)], as: .backlog, at: start)
    for seconds in [10, 20] {
      XCTAssertEqual(queue.popFirst()?.content, .screen)
      XCTAssertFalse(queue.dropExcessBacklog(at: start + .seconds(seconds)), "画面を送っている間")
      queue.finishSending(at: start + .seconds(seconds))
    }

    XCTAssertFalse(queue.dropExcessBacklog(at: start + .seconds(21)))
    XCTAssertTrue(queue.dropExcessBacklog(at: start + .seconds(22)))
  }

  func testOnlyTheMainScreenKeepsLongOutputHoweverOldItIs() {
    let output = [Frame(kind: 0, payload: [UInt8](repeating: 0, count: 4 * 1024 * 1024))]
    for (limit, isDropped) in [(FrameQueue.Limit.main, false), (.additional, true)] {
      var queue = FrameQueue()
      queue.limit = limit
      queue.append(output, as: .backlog, at: start)
      XCTAssertEqual(queue.dropExcessBacklog(at: start), isDropped)
      XCTAssertFalse(queue.dropExcessBacklog(at: start + .seconds(100)))
    }
  }

  private func frame(_ kind: UInt8) -> Frame { Frame(kind: kind, payload: [0]) }
}
