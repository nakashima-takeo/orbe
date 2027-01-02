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

  let key = P256.KeyAgreement.PrivateKey()
  let clock = ManualClock()
  let tailnet = FakeTailnet()
  let lock = FakeLock()
  var date = RemoteMac.date - Phone.clockOffset
  var reveals: RevealCount?
  var canSave = true
  private var links: [MacLink] = []
  private var registrations: [MacRegistration] = []

  var publicKey: Data { key.publicKey.compressedRepresentation }

  func link(to mac: RegisteredMac) -> MacLink {
    let link = MacLink(
      mac, key: DeviceKey(key), tailnet: tailnet.interface, access: lock.access,
      clock: LinkClock(clock), date: { self.date })
    links.append(link)
    return link
  }

  struct Registering {
    let registration: MacRegistration
    let attempt: Attempt<MacLink, RegistrationFailure>

    @MainActor func awaitCode(
      after last: String? = nil, file: StaticString = #filePath, line: UInt = #line
    ) throws -> String {
      pumpMain(
        until: { registration.code != nil && registration.code != last }, "番号が出ない", file: file,
        line: line)
      return try XCTUnwrap(registration.code, file: file, line: line)
    }
  }

  func register(
    _ info: RegistrationInfo, as name: String = "iPhone", known: RegisteredMac? = nil
  ) -> Registering {
    let registration = MacRegistration(
      info, known: known, deviceName: name, key: DeviceKey(key), reveals: reveals,
      saving: {
        guard self.canSave else { throw CocoaError(.fileWriteNoPermission) }
        self.reveals = $0
      }, tailnet: tailnet.interface, access: lock.access, clock: LinkClock(clock),
      date: { self.date })
    registrations.append(registration)
    return Registering(
      registration: registration,
      attempt: Attempt { () async throws(RegistrationFailure) in
        let link = try await registration.run()
        self.links.append(link)
        return link
      })
  }

  func approve(
    _ registering: Registering, on mac: RemoteMac, file: StaticString = #filePath,
    line: UInt = #line
  ) throws {
    let code = try registering.awaitCode(file: file, line: line)
    pumpMain(
      until: { mac.pending?.candidate?.code.digits == code }, "番号が届かない", file: file, line: line)
    registering.registration.accept(code)
    try mac.approve(file: file, line: line)
  }

  func connect(
    to mac: RemoteMac, file: StaticString = #filePath, line: UInt = #line
  ) throws -> MacLink {
    let registering = register(try mac.offer(file: file, line: line))
    try approve(registering, on: mac, file: file, line: line)
    let link = try registering.attempt.value(file: file, line: line)
    pumpMain(until: { link.status == .connected }, "\(link.status)", file: file, line: line)
    return link
  }

  // 確認が返る前に進めると、接続が切れる。要求の期限が残り 5 秒の時と見分けるため、待ち全体の並びで比べる。
  func pass(
    _ seconds: TimeInterval, file: StaticString = #filePath, line: UInt = #line
  ) throws {
    pumpMain(until: { waits.first == 5 }, "確認が返らない: \(waits)", file: file, line: line)
    for _ in stride(from: 0, to: seconds, by: 5) {
      let others = waits.dropFirst().map { $0 - 5 }.filter { $0 > 0 }
      clock.advance(by: 5)
      awaitWaits(([5] + others).sorted(), file: file, line: line)
    }
  }

  func hangUp() {
    for link in links { link.close() }
    for registration in registrations { registration.cancel() }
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

@MainActor
final class FakeLock {
  private(set) var isLocked = false
  private var watchers: [AsyncStream<Void>.Continuation] = []

  var watchCount: Int { watchers.count }

  var access: KeyAccess {
    KeyAccess(
      isAllowed: { !self.isLocked },
      changes: { AsyncStream { self.watchers.append($0) } })
  }

  func lock() { isLocked = true }

  func unlock() {
    isLocked = false
    for watcher in watchers { watcher.yield() }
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

extension OrbeTestCase {
  // つながるだけで、何も応えない。
  @MainActor func keepSilent(_ listener: RemoteListener) {
    let accepted = LockedBox<[Int32]>([])
    listener.start(from: RemoteMac.loopbackRange) { descriptor in
      accepted.mutate { $0.append(descriptor) }
    }
    addTeardownBlock {
      listener.close()
      for descriptor in accepted.get() { close(descriptor) }
    }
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
