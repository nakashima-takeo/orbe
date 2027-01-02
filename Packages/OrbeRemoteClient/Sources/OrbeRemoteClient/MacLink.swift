import Foundation
import OSLog
import Observation
import OrbeRemoteWire

@MainActor @Observable
public final class MacLink {
  public enum Status: Equatable, Sendable {
    case connecting
    case connected
    case unreachable(UnreachableReason)
  }

  static let connectionTimeout = Duration.seconds(10)
  private static let longestRequestDelay = Duration.seconds(15)
  private static let gracePeriod = Duration.seconds(15)
  static let quickRetryInterval = Duration.seconds(1)
  private static let retryIntervals = (first: Duration.seconds(2), longest: Duration.seconds(30))
  private static let log = Logger(subsystem: "dev.orbe.ios", category: "link")

  public private(set) var mac: RegisteredMac
  public private(set) var status = Status.connecting
  public private(set) var state: RemoteState?
  public private(set) var snapshotID: UUID?
  public private(set) var clockOffset: TimeInterval = 0
  public private(set) var canStartFromSources = false
  public private(set) var canQueueInstructions = false
  @ObservationIgnored public var pushDestination: PushDestination? {
    didSet { if pushDestination != oldValue { registerPush() } }
  }

  @ObservationIgnored private let key: DeviceKey
  @ObservationIgnored private let tailnet: TailnetInterface
  @ObservationIgnored private let access: KeyAccess
  @ObservationIgnored private let clock: SteadyClock
  @ObservationIgnored private let date: () -> Date
  @ObservationIgnored private let requests: RequestQueue
  @ObservationIgnored private var connection: MacConnection?
  @ObservationIgnored private var lastFailure = UnreachableReason.noResponse
  @ObservationIgnored private var retryInterval = retryIntervals.first
  @ObservationIgnored private var isClosed = false
  @ObservationIgnored private var watches: [Task<Void, Never>] = []
  @ObservationIgnored private var connecting: Task<Void, Never>?
  @ObservationIgnored private var retryWait: Task<Void, Never>?
  @ObservationIgnored private var grace: Task<Void, Never>?

  public convenience init(
    _ mac: RegisteredMac, key: DeviceKey, tailnet: TailnetInterface = .tailscale,
    access: KeyAccess = .always, clock: any Clock<Duration> = ContinuousClock(),
    date: @escaping () -> Date = { Date() }
  ) {
    self.init(
      mac, key: key, tailnet: tailnet, access: access, clock: SteadyClock(clock), date: date)
  }

  init(
    _ mac: RegisteredMac, key: DeviceKey, tailnet: TailnetInterface, access: KeyAccess,
    clock: SteadyClock, date: @escaping () -> Date
  ) {
    self.mac = mac
    self.key = key
    self.tailnet = tailnet
    self.access = access
    self.clock = clock
    self.date = date
    requests = RequestQueue(clock: clock)
  }

  public func resume() { resume(following: nil) }

  func resume(following greeted: GreetedConnection?) {
    guard !isClosed else { return }
    guard watches.isEmpty else { return skipRetryWait() }
    connection = greeted?.connection
    startGrace()
    watches = [tailnet.changes(), access.changes()].map { changes in
      Task { [weak self] in
        for await _ in changes { self?.skipRetryWait() }
      }
    }
    keepConnected(following: greeted)
  }

  public func suspend() {
    if status == .connected { mac.lastConnectedAt = date() }
    for task in watches + [connecting, retryWait, grace].compactMap(\.self) { task.cancel() }
    watches = []
    connection?.close()
    (connection, requests.connection) = (nil, nil)
    status = .connecting
    requests.fail(.noResponse)
  }

  public func close() {
    isClosed = true
    requests.cancel()
    suspend()
  }

  public func unregister() async -> Bool {
    guard !isClosed else { return false }
    isClosed = true
    defer { close() }
    guard status == .connected, let connection else { return false }
    let timeout = clock.run(after: Self.connectionTimeout) { connection.close() }
    defer { timeout.cancel() }
    do {
      try await connection.unregister()
      return true
    } catch {
      return false
    }
  }

  // 利用者が押した時に 1 回だけ作り、同じ操作のやり直しにも使う。
  public func makeDeadline() -> ContinuousClock.Instant { clock.now + Self.longestRequestDelay }

  func request<Reply: Decodable & Sendable>(
    _ verb: Verb, _ params: some Encodable & Sendable, by deadline: ContinuousClock.Instant? = nil
  ) async throws(RequestFailure) -> Reply {
    guard !isClosed else { throw .cancelled }
    skipRetryWait()
    return try await requests.run(verb, params, by: deadline ?? makeDeadline())
  }

  private func keepConnected(following greeted: GreetedConnection?) {
    connecting = Task {
      var greeted = greeted
      while !Task.isCancelled {
        await access.wait()
        guard !Task.isCancelled else { return }
        do throws(UnreachableReason) {
          await follow(try await connect(by: greeted.take()))
        } catch {
          guard !Task.isCancelled else { return }
          didFail(error)
        }
        await waitToRetry()
      }
    }
  }

  private func skipRetryWait() {
    retryInterval = Self.retryIntervals.first
    retryWait?.cancel()
  }

  private func connect(
    by greeted: GreetedConnection?
  ) async throws(UnreachableReason) -> MacConnection {
    guard mac.endpoint.canBeTried(on: tailnet) else { throw .noTailnet }
    guard let connection = greeted?.connection ?? open() else { throw .macUnreachable }
    self.connection = connection
    let timeout = clock.run(after: Self.connectionTimeout) { connection.close() }
    defer { timeout.cancel() }
    do throws(UnreachableReason) {
      try await signIn(on: connection, following: greeted)
      return connection
    } catch {
      connection.close()
      throw error
    }
  }

  private func open() -> MacConnection? {
    MacConnection.open(to: mac.destination, key: key, clock: clock)
  }

  private func signIn(
    on connection: MacConnection, following greeted: GreetedConnection?
  ) async throws(UnreachableReason) {
    let reply = if let greeted { greeted.reply } else { try await connection.greet() }
    let offset = reply.now.date.timeIntervalSince(greeted?.repliedAt ?? date())
    guard reply.macId == mac.id, reply.endpoint == mac.endpoint.text else {
      // 応えたのは本物の Mac なので、解除を送ると、正しい登録まで消える。
      Self.log.error("登録した Mac の ID か宛先が、Mac の答えと異なる")
      throw .noResponse
    }
    let verbs = Set(reply.verbs.compactMap(Verb.init))
    guard verbs.isSuperset(of: Verb.needed) else { throw .orbeOutdated }
    let state = try await connection.watchState()
    guard !Task.isCancelled else { throw .noResponse }
    clockOffset = offset
    canStartFromSources = verbs.isSuperset(of: Verb.neededToStartFromSources)
    canQueueInstructions = verbs.contains(.cancelInstruction)
    self.state = state.inOrder
    snapshotID = UUID()
    mac.name = reply.macName
    mac.lastConnectedAt = date()
    grace?.cancel()
    status = .connected
    requests.connection = connection
    registerPush()
  }

  private func registerPush() {
    guard let pushDestination, let connection = requests.connection else { return }
    connection.send(.registerPush, pushDestination) { (result: Result<Nothing, RequestFailure>) in
      guard case .failure(let failure) = result else { return }
      Self.log.error("通知の宛先を登録できない: \(String(describing: failure), privacy: .public)")
    }
  }

  private func follow(_ connection: MacConnection) async {
    for await event in connection.events {
      guard !Task.isCancelled else { return }
      switch event {
      case .change(let change): state = state?.applying(change)
      case .reply(let deliver): deliver()
      }
    }
    guard !Task.isCancelled else { return }
    requests.connection = nil
    mac.lastConnectedAt = date()
    startGrace()
  }

  private func startGrace() {
    status = .connecting
    lastFailure = .noResponse
    grace = clock.run(after: Self.gracePeriod) { [weak self] in
      guard let self else { return }
      giveUp(lastFailure)
    }
  }

  private func didFail(_ reason: UnreachableReason) {
    lastFailure = reason
    if status != .connecting || reason == .orbeOutdated { giveUp(reason) }
  }

  private func giveUp(_ reason: UnreachableReason) {
    grace?.cancel()
    if status == .connecting { retryInterval = Self.retryIntervals.first }
    status = .unreachable(reason)
    requests.fail(reason)
  }

  private func waitToRetry() async {
    guard !Task.isCancelled else { return }
    let interval = status == .connecting ? Self.quickRetryInterval : retryInterval
    if status != .connecting {
      retryInterval = min(retryInterval * 2, Self.retryIntervals.longest)
    }
    let wait = clock.run(after: interval) {}
    retryWait = wait
    await wait.value
  }
}
