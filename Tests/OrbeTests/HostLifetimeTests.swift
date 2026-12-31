import OrbeTestSupport
import XCTest

@testable import OrbeTerminalHost

final class HostLifetimeTests: OrbeTestCase {
  private typealias Limit = (delay: DispatchTimeInterval, fire: @Sendable () -> Void)

  private let limits = LockedBox<[Limit]>([])
  private let steps = LockedBox<[String]>([])

  func testAQuitRequestIsNeitherFollowedNorRememberedWhileAScreenIsConnected() {
    let lifetime = HostLifetime(onStop: {}, onEnd: {})
    XCTAssertTrue(lifetime.admitConnection())
    XCTAssertTrue(lifetime.admitTerminal())

    lifetime.quitRequested()
    XCTAssertTrue(lifetime.admitTerminal(), "画面側がつながっている間の要求で、終わり始めた")
    lifetime.connectionClosed()
    XCTAssertTrue(lifetime.admitTerminal(), "画面側がつながっている間の要求で、切れた後に終わり始めた")

    lifetime.quitRequested()
    XCTAssertFalse(lifetime.admitTerminal(), "画面側がつながっていないのに、要求に従わない")
  }

  func testAStopEndsAtItsLimitEvenIfTheStopItselfIsBlocked() throws {
    for hasTerminal in [false, true] {
      let name = "端末がある: \(hasTerminal)"
      steps.set([])
      let resume = DispatchSemaphore(value: 0)
      let lifetime = lifetime(onStop: { resume.wait() })
      if hasTerminal { XCTAssertTrue(lifetime.admitTerminal()) }

      lifetime.stop()
      let limit = try XCTUnwrap(limits.get().last)
      XCTAssertEqual(limit.delay, .seconds(5), name)
      limit.fire()

      XCTAssertEqual(steps.get(), ["end"], "\(name): 詰まったまま終わらない")
      resume.signal()
      XCTAssertTrue(sleepUntil(10) { self.steps.get().contains("stop") }, name)
      if hasTerminal { lifetime.terminalEnded() }
      XCTAssertEqual(steps.get(), ["end", "stop"], "\(name): 2 度終わる")
    }
  }

  func testAStopEndsOnceAfterItIsDone() {
    let lifetime = lifetime()
    XCTAssertTrue(lifetime.admitTerminal())

    lifetime.stop()
    XCTAssertTrue(sleepUntil(10) { self.steps.get() == ["stop"] }, "\(steps.get())")
    lifetime.terminalEnded()
    XCTAssertTrue(sleepUntil(10) { self.steps.get() == ["stop", "end"] }, "\(steps.get())")
    limits.get().forEach { $0.fire() }

    XCTAssertEqual(steps.get(), ["stop", "end"])
  }

  func testAnIdleLimitCountsOnlyFromTheLastUse() throws {
    let lifetime = lifetime()
    XCTAssertTrue(lifetime.admitConnection())
    lifetime.connectionClosed()
    XCTAssertTrue(lifetime.admitConnection())
    XCTAssertEqual(limits.get().map(\.delay), [.seconds(10), .seconds(10)])

    limits.get().forEach { $0.fire() }
    XCTAssertTrue(lifetime.admitTerminal(), "使われているのに、前の期限で終わり始めた")

    lifetime.connectionClosed()
    XCTAssertEqual(limits.get().count, 2, "端末があるのに、期限を数え始めた")
    lifetime.terminalEnded()
    try XCTUnwrap(limits.get().last).fire()
    XCTAssertFalse(lifetime.admitConnection(), "使われなくなって期限が来たのに、終わり始めない")
  }

  private func lifetime(onStop: @escaping @Sendable () -> Void = {}) -> HostLifetime {
    HostLifetime(
      schedule: { [limits] delay, fire in limits.mutate { $0.append((delay, fire)) } },
      onStop: { [steps] in
        onStop()
        steps.mutate { $0.append("stop") }
      },
      onEnd: { [steps] in steps.mutate { $0.append("end") } })
  }
}
