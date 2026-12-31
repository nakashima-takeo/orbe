import CryptoKit
import Foundation
import OrbeRemoteClient
import OrbeRemoteWire
import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class Phone {
  static let clockOffset: TimeInterval = 90

  let key = P256.Signing.PrivateKey()
  let clock = ManualClock()
  let tailnet = FakeTailnet()
  var date = RemoteMac.date - Phone.clockOffset
  private var links: [MacLink] = []

  var deviceKey: DeviceKey {
    DeviceKey(publicKey: key.publicKey.compressedRepresentation) { [key] in
      try key.signature(for: $0).rawRepresentation
    }
  }

  func link(to mac: RegisteredMac) -> MacLink {
    let link = MacLink(
      mac, key: deviceKey, tailnet: tailnet.interface, clock: LinkClock(clock),
      date: { self.date })
    links.append(link)
    return link
  }

  func register(
    _ info: RegistrationInfo, as name: String = "iPhone"
  ) -> Attempt<MacLink, RegistrationFailure> {
    Attempt { () async throws(RegistrationFailure) in
      let link = try await MacLink.register(
        info, deviceName: name, key: self.deviceKey, tailnet: self.tailnet.interface,
        clock: LinkClock(self.clock), date: { self.date })
      self.links.append(link)
      return link
    }
  }

  func connect(
    to mac: RemoteMac, file: StaticString = #filePath, line: UInt = #line
  ) throws -> MacLink {
    try register(mac.offer(file: file, line: line)).value(file: file, line: line)
  }

  func hangUp() {
    for link in links { link.close() }
  }

  var waits: [Int] {
    clock.scheduled.map { Int(($0.deadline - clock.timerNow).rounded()) }.sorted()
  }

  func awaitWaits(
    _ seconds: [Int], file: StaticString = #filePath, line: UInt = #line
  ) {
    pumpMain(until: { waits == seconds }, "\(waits)", file: file, line: line)
  }
}

final class FakeTailnet: @unchecked Sendable {
  private let lock = NSLock()
  private var isUp = true
  private var watchers: [AsyncStream<Void>.Continuation] = []

  var interface: TailnetInterface {
    TailnetInterface(
      isUp: { self.lock.withLock { self.isUp } },
      changes: {
        AsyncStream { watcher in self.lock.withLock { self.watchers.append(watcher) } }
      })
  }

  func turn(isUp: Bool) { lock.withLock { self.isUp = isUp } }

  func changePath() {
    for watcher in lock.withLock({ watchers }) { watcher.yield() }
  }
}

struct LinkClock: Clock {
  struct Instant: InstantProtocol {
    let elapsed: Duration

    func advanced(by duration: Duration) -> Instant { Instant(elapsed: elapsed + duration) }
    func duration(to other: Instant) -> Duration { other.elapsed - elapsed }
    static func < (lhs: Instant, rhs: Instant) -> Bool { lhs.elapsed < rhs.elapsed }
  }

  private let timers: TimerClock
  private let origin: TimerClock.Instant

  init(_ clock: ManualClock) {
    timers = clock.makeTimers().clock
    origin = timers.now()
  }

  var now: Instant { Instant(elapsed: .seconds(timers.now() - origin)) }
  var minimumResolution: Duration { .zero }

  func sleep(until deadline: Instant, tolerance _: Duration?) async throws {
    let alarm = AsyncStream<Void> { continuation in
      let cancel = timers.schedule(origin + deadline.elapsed / .seconds(1), .main) {
        continuation.finish()
      }
      continuation.onTermination = { _ in cancel() }
    }
    for await _ in alarm {}
    try Task.checkCancellation()
  }
}

@MainActor
final class Attempt<Value: Sendable, Failure: Error> {
  private(set) var result: Result<Value, Failure>?
  private var task: Task<Void, Never>?

  init(_ work: @escaping @MainActor () async throws(Failure) -> Value) {
    task = Task {
      do throws(Failure) { result = .success(try await work()) } catch { result = .failure(error) }
    }
  }

  func cancel() { task?.cancel() }

  func value(file: StaticString = #filePath, line: UInt = #line) throws -> Value {
    try outcome(file: file, line: line).get()
  }

  func failure(file: StaticString = #filePath, line: UInt = #line) throws -> Failure? {
    switch try outcome(file: file, line: line) {
    case .success(let value):
      XCTFail("失敗しない: \(value)", file: file, line: line)
      return nil
    case .failure(let error): return error
    }
  }

  private func outcome(file: StaticString, line: UInt) throws -> Result<Value, Failure> {
    pumpMain(until: { result != nil }, "終わらない", file: file, line: line)
    return try XCTUnwrap(result, file: file, line: line)
  }
}

extension RemoteMac {
  func publish(_ state: RemoteState) {
    target.remoteState = state
    server.remoteStateDidChange()
  }

  func goAway() { monitor.change(to: nil) }

  func comeBack() { monitor.change(to: Self.loopback) }
}
