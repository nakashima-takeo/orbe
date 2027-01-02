import Foundation
import OrbeRemoteWire
import os

@MainActor
final class RemoteAccess {
  enum Status: Equatable {
    case off
    case noDevice
    case listening(port: UInt16)
    case noTailnet
    case portInUse(UInt16)
    case failed(String)
    case relay(RelayConnector.Status)
  }

  let identity: MacIdentity
  let clock: TimerClock
  let remoteClock: RemoteClock
  let date: () -> Date
  let requestLog: RemoteRequestLog

  let server: ControlServer
  let expectedPeers: ExpectedPeers
  private let file: RemoteAccessFile
  private let monitor: any TailnetAddressMonitoring
  private let network: NetworkWatch
  private let makeRelayChannel: RelayChannel.Make
  let peers: TailnetAddress.Range
  let offersRelay: Bool
  private let makeMacKey: () throws -> MacKey
  private var isStarted = false
  var isAsleep = false
  private(set) var contents: RemoteAccessFile.Contents? {
    didSet { expectedPeers.update(contents, offer) }
  }
  private(set) var saveError: (any Error)?
  var registration: Registration? {
    didSet { expectedPeers.update(contents, offer) }
  }
  var chosenRoute: RemoteRoute?
  let visitorCount = OSAllocatedUnfairLock(initialState: 0)
  var visitors: [RemoteVisitor] = []
  var cancelExpiry: () -> Void = {}
  private(set) var entrance: (any RemoteEntrance)?
  private var cancelResumption: () -> Void = {}
  private var listeners: [UUID: () -> Void] = [:]

  init(
    server: ControlServer, file: RemoteAccessFile, identity: MacIdentity,
    monitor: any TailnetAddressMonitoring, network: NetworkWatch = .system,
    peers: TailnetAddress.Range = .tailscale, offersRelay: Bool = false,
    clock: TimerClock = .continuous, date: @escaping () -> Date = Date.init,
    makeMacKey: @escaping () throws -> MacKey = MacKey.make,
    makeRelayChannel: @escaping RelayChannel.Make = RelayChannel.init(to:allowing:)
  ) {
    self.server = server
    self.file = file
    requestLog = RemoteRequestLog(directory: file.directory, date: date)
    self.identity = identity
    self.monitor = monitor
    self.network = network
    self.makeRelayChannel = makeRelayChannel
    self.peers = peers
    self.offersRelay = offersRelay
    self.clock = clock
    remoteClock = RemoteClock(clock)
    expectedPeers = ExpectedPeers(clock: clock)
    self.date = date
    self.makeMacKey = makeMacKey
    contents = try? file.read(macId: identity.id.get())
    if contents?.devices.isEmpty == true { requestLog.forgetAll() }
    requestLog.onChange = { [weak server] in server?.remoteStateDidChange() }
    server.remoteAccess = self
    expectedPeers.update(contents, nil)
  }

  static func forThisMac(offersRelay: Bool = false) -> RemoteAccess? {
    StateDir.base().map { stateDir in
      RemoteAccess(
        server: .shared, file: RemoteAccessFile(directory: stateDir),
        identity: .current(stateDir: stateDir), monitor: SystemTailnetAddressMonitor(),
        offersRelay: offersRelay)
    }
  }

  var isEnabled: Bool { contents?.isEnabled == true }

  var devices: [RegisteredDevice] { contents?.devices ?? [] }

  var acceptsAnswers: Bool { isEnabled && !devices.isEmpty }

  var canRegister: Bool { contents != nil && (isEnabled || devices.isEmpty) }

  // Tailscale の変化を見張るのは待ち受ける間だけなので、そのほかの時にも読めるようにする。
  var isOnTailnet: Bool { monitor.readOnce() != nil }

  var status: Status {
    if case .failure(let error) = identity.id { return .failed(Self.reason(error)) }
    guard isEnabled || devices.isEmpty else { return .off }
    return entrance?.status ?? .noDevice
  }

  var endpoint: RemoteEndpoint? { entrance?.endpoint }

  var registrationInfo: RegistrationInfo? {
    guard let contents, let macKey = contents.macKey, let offer, let endpoint else { return nil }
    if case .relay(let relay) = status, relay.isFailure { return nil }
    return RegistrationInfo(
      macId: contents.macId, macName: identity.name(), endpoint: endpoint,
      macKey: macKey.publicKey, secret: offer.secret, expiresAt: offer.expiresAt)
  }

  func addListener(_ listener: @escaping () -> Void) -> UUID {
    let id = UUID()
    listeners[id] = listener
    return id
  }

  func removeListener(_ id: UUID) { listeners[id] = nil }

  func notify() {
    for listener in listeners.values { listener() }
  }

  static func reason(_ error: POSIXError) -> String {
    String(cString: strerror(error.code.rawValue))
  }

  func start() {
    isStarted = true
    refresh()
  }

  func stop() {
    isStarted = false
    closeOffer(nil)
    disconnectAll()
    refresh()
    if saveError != nil { saveOrLog() }
  }

  func setEnabled(_ isEnabled: Bool) {
    contents?.isEnabled = isEnabled
    if !isEnabled {
      closeOffer(nil)
      disconnectAll()
    }
    saveOrLog()
    refresh()
  }

  // 接続方法が決まっていれば、渡した値は使わない。省くと、前の登録の情報と同じ方法で作り直す。
  func offerRegistration(by route: RemoteRoute? = nil) {
    guard canRegister else { return }
    let route = route ?? chosenRoute ?? .tailscale
    endOffer(with: nil, answering: ControlError(.registrationExpired))
    chosenRoute = route
    do {
      // 登録が 1 台も無ければ、前の鍵を知る人を締め出すために作り直す。
      if devices.isEmpty || contents?.macKey == nil { contents?.macKey = try makeMacKey() }
    } catch {
      Log.remote.error(
        """
        cannot make the key: \(Log.errorSummary(error), privacy: .public) \
        (\(String(describing: error), privacy: .private))
        """)
      registration = .ended(.keyFailed(error.localizedDescription))
      return refresh()
    }
    change { $0.isEnabled = true }
    registration = .preparing(RegistrationPreparation())
    refresh()
  }

  func update(_ deviceKey: Data, _ change: (inout RegisteredDevice) -> Void) {
    guard let index = devices.firstIndex(where: { $0.deviceKey == deviceKey }) else { return }
    self.change { change(&$0.devices[index]) }
    notify()
  }

  @discardableResult
  func remove(_ deviceKey: Data, except kept: Connection? = nil) -> (any Error)? {
    contents?.devices.removeAll { $0.deviceKey == deviceKey }
    disconnect(deviceKey, except: kept)
    saveOrLog()
    if devices.isEmpty { requestLog.forgetAll() } else { requestLog.forget(deviceKey) }
    refresh()
    return saveError
  }

  func device(_ deviceKey: Data, registeredAs registrationId: Data) -> RegisteredDevice? {
    guard isEnabled else { return nil }
    return devices.first {
      $0.deviceKey == deviceKey && $0.linkSecret.registrationId == registrationId
    }
  }

  func check(_ caller: RemoteCaller) throws(ControlError) {
    guard device(caller.deviceKey, registeredAs: caller.registrationId) != nil else {
      throw Self.notAccepted
    }
    guard remoteClock.now <= caller.validUntil else {
      throw ControlError(code: -32000, message: "request expired")
    }
  }

  func commit(_ change: (inout RemoteAccessFile.Contents) -> Void) throws {
    guard var changed = contents else { return }
    change(&changed)
    try file.write(changed)
    contents = changed
    saveError = nil
  }

  // 保存に失敗しても、変えたままにして、次に保存する。
  func change(_ change: (inout RemoteAccessFile.Contents) -> Void) {
    if var changed = contents {
      change(&changed)
      contents = changed
    }
    saveOrLog()
  }

  private func saveOrLog() {
    do {
      try commit { _ in }
    } catch {
      saveError = error
      Log.remote.error(
        """
        cannot save the settings: \(Log.errorSummary(error), privacy: .public) \
        (\(String(describing: error), privacy: .private))
        """)
    }
  }

  private var wantedRoute: RemoteRoute? {
    guard isStarted, isEnabled, !isAsleep, !devices.isEmpty || isRegistering else { return nil }
    return route
  }

  private func makeEntrance(_ route: RemoteRoute) -> (any RemoteEntrance)? {
    switch route {
    case .tailscale: TailnetEntrance(for: self, watching: monitor)
    case .relay:
      relay.map { RelayConnector(to: $0, for: self, watching: network, by: makeRelayChannel) }
    }
  }

  func closeEntrance() {
    entrance?.close()
    entrance = nil
  }

  func refresh() {
    let route = wantedRoute
    if let entrance, entrance.route != route { closeEntrance() }
    if entrance == nil, let route, let opening = makeEntrance(route) {
      entrance = opening
      opening.open()
    }
    entrance?.update(for: allowedSecrets)
    advancePreparation()
    cancelResumption()
    cancelResumption =
      expectedPeers.nextResumption.map { resumption in
        clock.schedule(resumption, .main) { [weak self] in
          MainActor.assumeIsolated { self?.refresh() }
        }
      } ?? {}
    notify()
  }
}
