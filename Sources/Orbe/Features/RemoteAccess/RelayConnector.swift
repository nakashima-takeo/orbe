import Foundation
import OrbeRemoteWire

@MainActor
final class RelayConnector: RemoteEntrance {
  enum Status: Equatable {
    case connecting
    case waiting
    case unreachable
    case missing
    case refused
    case limitReached

    var isFailure: Bool {
      switch self {
      case .connecting, .waiting: false
      case .unreachable, .missing, .refused, .limitReached: true
      }
    }
  }

  private static let openingLimit: TimeInterval = 10
  private static let pingInterval: TimeInterval = 30
  private static let firstRetryInterval: TimeInterval = 1
  private static let longestRetryInterval: TimeInterval = 30
  // 中継が書き換えられ、つながるとすぐに切ることをくり返しても、通信が増え続けないようにする。
  private static let openingsPerSecond = 5

  let route = RemoteRoute.relay
  private unowned let access: RemoteAccess
  private let relay: RelayInstallation
  private let clock: TimerClock
  private let watchNetwork: NetworkWatch
  private let makeChannel: RelayChannel.Make
  private var stopWatching: () -> Void = {}
  private var secrets: [RegistrationSecret] = []
  private var waiting: (any RelayWaiting)?
  private(set) var isReady = false
  private var state = Status.connecting
  private var openings: [TimerClock.Instant] = []
  private var retryInterval = firstRetryInterval
  private var nextOpening: TimerClock.Instant?
  private var cancelTimer: () -> Void = {}

  init(
    to relay: RelayInstallation, for access: RemoteAccess, watching network: NetworkWatch,
    by makeChannel: @escaping RelayChannel.Make
  ) {
    self.relay = relay
    self.access = access
    clock = access.clock
    watchNetwork = network
    self.makeChannel = makeChannel
  }

  var endpoint: RemoteEndpoint? { .relay(relay.url) }

  var status: RemoteAccess.Status { .relay(state) }

  func open() {
    stopWatching = watchNetwork.start { [weak self] in self?.reopen() }
  }

  func update(for secrets: [RegistrationSecret]) {
    if secrets == self.secrets { return wait() }
    self.secrets = secrets
    reopen()
  }

  func close() {
    stopWatching()
    discardWaiting()
  }

  private func reopen() {
    discardWaiting()
    (nextOpening, retryInterval) = (nil, Self.firstRetryInterval)
    wait()
  }

  private func discardWaiting() {
    cancelTimer()
    waiting?.cancel()
    (waiting, isReady) = (nil, false)
  }

  private func wait() {
    guard waiting == nil, access.hasRoomForVisitor else { return }
    let now = clock.now()
    openings.removeAll { now - $0 >= 1 }
    var start = nextOpening ?? now
    if openings.count >= Self.openingsPerSecond { start = max(start, openings[0] + 1) }
    guard start <= now else { return schedule(at: start) { $0.wait() } }
    openings.append(now)
    nextOpening = nil
    let channel = makeChannel(relay, secrets)
    waiting = channel
    schedule(at: now + Self.openingLimit) { $0.lose(.unreachable) }
    channel.wait { [weak self, weak channel] event in
      guard let self, let channel, channel === waiting else { return }
      handle(event, from: channel)
    }
  }

  private func handle(_ event: RelayChannel.Event, from channel: any RelayWaiting) {
    switch event {
    case .opened:
      (isReady, state, retryInterval) = (true, .waiting, Self.firstRetryInterval)
      ping(channel)
      access.recordRelay(isMissing: false)
      access.refresh()
    case .paired:
      cancelTimer()
      (waiting, isReady) = (nil, false)
      access.visitorCount.withLock { $0 += 1 }
      access.welcome(channel, on: channel.queue)
      wait()
    case .ended(let ending):
      let state = Status(ending)
      if state == .missing || state == .refused {
        access.recordRelay(isMissing: state == .missing)
      }
      lose(state)
    }
  }

  private func ping(_ channel: any RelayWaiting) {
    var isAnswered = false
    channel.ping { isAnswered = true }
    schedule(at: clock.now() + Self.pingInterval) { connector in
      if isAnswered { connector.ping(channel) } else { connector.lose(.connecting) }
    }
  }

  private func lose(_ state: Status) {
    discardWaiting()
    self.state = state
    nextOpening = clock.now() + retryInterval
    retryInterval = min(retryInterval * 2, Self.longestRetryInterval)
    wait()
    access.refresh()
  }

  private func schedule(
    at deadline: TimerClock.Instant, _ action: @escaping @MainActor (RelayConnector) -> Void
  ) {
    cancelTimer()
    cancelTimer = clock.schedule(deadline, .main) { [weak self] in
      MainActor.assumeIsolated { self.map(action) }
    }
  }
}

extension RelayConnector.Status {
  fileprivate init(_ ending: RelaySocket.Ending) {
    self =
      switch ending {
      case .refused: .refused
      case .missing: .missing
      case .limitReached: .limitReached
      case .absent, .noNetwork, .unreachable: .unreachable
      case .closed, .lost: .connecting
      }
  }
}
