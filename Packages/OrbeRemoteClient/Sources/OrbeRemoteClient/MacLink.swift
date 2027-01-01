import Foundation
import Network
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

  private static let connectionTimeout = Duration.seconds(10)
  private static let gracePeriod = Duration.seconds(15)
  private static let quickRetryInterval = Duration.seconds(1)
  private static let retryIntervals = (first: Duration.seconds(2), longest: Duration.seconds(30))
  private static let log = Logger(subsystem: "dev.orbe.ios", category: "link")

  public private(set) var mac: RegisteredMac
  public private(set) var status = Status.connecting
  public private(set) var state: RemoteState?
  public private(set) var snapshotID: UUID?
  public private(set) var clockOffset: TimeInterval = 0
  public private(set) var canStartFromSources = false
  @ObservationIgnored public var pushDestination: PushDestination? {
    didSet { if pushDestination != oldValue { registerPush() } }
  }

  @ObservationIgnored private let key: DeviceKey
  @ObservationIgnored private let tailnet: TailnetInterface
  @ObservationIgnored private let clock: any Clock<Duration>
  @ObservationIgnored private let date: () -> Date
  @ObservationIgnored private let requests = RequestQueue()
  @ObservationIgnored private var connection: MacConnection?
  @ObservationIgnored private var lastFailure = UnreachableReason.noResponse
  @ObservationIgnored private var retryInterval = retryIntervals.first
  @ObservationIgnored private var isClosed = false
  @ObservationIgnored private var pathWatch: Task<Void, Never>?
  @ObservationIgnored private var connecting: Task<Void, Never>?
  @ObservationIgnored private var retryWait: Task<Void, Never>?
  @ObservationIgnored private var grace: Task<Void, Never>?

  public init(
    _ mac: RegisteredMac, key: DeviceKey, tailnet: TailnetInterface = .tailscale,
    clock: any Clock<Duration> = ContinuousClock(), date: @escaping () -> Date = { Date() }
  ) {
    self.mac = mac
    self.key = key
    self.tailnet = tailnet
    self.clock = clock
    self.date = date
  }

  public static func register(
    _ info: RegistrationInfo, deviceName: String, key: DeviceKey,
    tailnet: TailnetInterface = .tailscale, clock: any Clock<Duration> = ContinuousClock(),
    date: @escaping () -> Date = { Date() }
  ) async throws(RegistrationFailure) -> MacLink {
    let link = MacLink(RegisteredMac(info), key: key, tailnet: tailnet, clock: clock, date: date)
    try await link.register(with: info, deviceName: deviceName)
    return link
  }

  public func resume() {
    guard !isClosed, pathWatch == nil else { return }
    startGrace()
    start()
  }

  public func suspend() {
    if status == .connected { mac.lastConnectedAt = date() }
    for task in [pathWatch, connecting, retryWait, grace] { task?.cancel() }
    (pathWatch, connecting) = (nil, nil)
    connection?.close()
    (connection, requests.connection) = (nil, nil)
    status = .connecting
  }

  public func close() {
    isClosed = true
    suspend()
    requests.cancel()
  }

  public func unregister() async -> Bool {
    guard !isClosed else { return false }
    isClosed = true
    defer { close() }
    guard status == .connected, let connection else { return false }
    let timeout = run(after: Self.connectionTimeout) { connection.close() }
    defer { timeout.cancel() }
    do {
      try await connection.unregister()
      return true
    } catch {
      return false
    }
  }

  func request<Reply: Decodable & Sendable>(
    _ verb: Verb, _ params: some Encodable & Sendable
  ) async throws(RequestFailure) -> Reply {
    guard !isClosed else { throw .cancelled }
    connectNow()
    return try await requests.run(verb, params)
  }

  private func register(
    with info: RegistrationInfo, deviceName: String
  ) async throws(RegistrationFailure) {
    guard tailnet.isUp() else { throw .noTailnet }
    guard let connection = open() else { throw .noResponse }
    let timeout = run(after: Self.connectionTimeout) { connection.close() }
    defer { timeout.cancel() }
    do throws(MacConnection.CallFailure) {
      try await connection.register(with: info, deviceName: deviceName, key: key)
    } catch {
      connection.close()
      throw RegistrationFailure(error, hasExpired: info.expiresAt.date <= date())
    }
    do throws(UnreachableReason) {
      try await signIn(on: connection)
      start(following: connection)
    } catch {
      connection.close()
      guard error == .orbeOutdated else { throw .noResponse }
      giveUp(error)
      start()
    }
  }

  private func start(following connection: MacConnection? = nil) {
    pathWatch = Task { [weak self, tailnet] in
      for await _ in tailnet.changes() { self?.skipRetryWait() }
    }
    keepConnected(following: connection)
  }

  private func keepConnected(following connection: MacConnection? = nil) {
    connecting = Task {
      if let connection {
        await follow(connection)
        await waitToRetry()
      }
      while !Task.isCancelled {
        do throws(UnreachableReason) {
          await follow(try await connect())
        } catch {
          guard !Task.isCancelled else { return }
          didFail(error)
          if error == .notRegistered {
            connecting = nil
            return
          }
        }
        await waitToRetry()
      }
    }
  }

  private func skipRetryWait() {
    retryInterval = Self.retryIntervals.first
    retryWait?.cancel()
  }

  private func connectNow() {
    skipRetryWait()
    if pathWatch != nil, connecting == nil { keepConnected() }
  }

  private func connect() async throws(UnreachableReason) -> MacConnection {
    guard tailnet.isUp() else { throw .noTailnet }
    guard let connection = open() else { throw .noResponse }
    let timeout = run(after: Self.connectionTimeout) { connection.close() }
    defer { timeout.cancel() }
    do throws(UnreachableReason) {
      try await signIn(on: connection)
      return connection
    } catch {
      connection.close()
      throw error
    }
  }

  private func open() -> MacConnection? {
    guard let address = IPv6Address(mac.host) else { return nil }
    let connection = MacConnection(to: address, port: mac.port)
    connection.open()
    self.connection = connection
    return connection
  }

  private func signIn(on connection: MacConnection) async throws(UnreachableReason) {
    let reply = try await connection.signIn(to: mac, key: key)
    let offset = reply.now.date.timeIntervalSince(date())
    let verbs = Set(reply.verbs.compactMap(Verb.init))
    guard verbs.isSuperset(of: Verb.needed) else { throw .orbeOutdated }
    let state = try await connection.watchState()
    guard !Task.isCancelled else { throw .noResponse }
    clockOffset = offset
    canStartFromSources = verbs.isSuperset(of: Verb.neededToStartFromSources)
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
    grace = run(after: Self.gracePeriod) { [weak self] in
      guard let self else { return }
      giveUp(lastFailure)
    }
  }

  private func didFail(_ reason: UnreachableReason) {
    lastFailure = reason
    if status != .connecting || reason.persists { giveUp(reason) }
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
    let wait = run(after: interval) {}
    retryWait = wait
    await wait.value
  }

  private func run(
    after duration: Duration, _ action: @escaping @MainActor () -> Void
  ) -> Task<Void, Never> {
    Task { [clock] in
      do { try await clock.sleep(for: duration) } catch { return }
      if !Task.isCancelled { action() }
    }
  }
}
