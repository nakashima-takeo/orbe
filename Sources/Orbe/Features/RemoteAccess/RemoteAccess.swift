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
  }

  enum Change {
    case status
    case registered(RegisteredDevice)
  }

  private static let ports: ClosedRange<UInt16> = 40_000...49_151
  private static let portAttempts = 20
  private static let retryInterval: TimeInterval = 10

  let identity: MacIdentity
  let clock: TimerClock
  let date: () -> Date
  let requestLog: RemoteRequestLog

  private let server: ControlServer
  private let file: RemoteAccessFile
  private let monitor: any TailnetAddressMonitoring
  private let peers: TailnetAddress.Range
  private var isStarted = false
  private(set) var contents: RemoteAccessFile.Contents?
  private(set) var saveError: (any Error)?
  private(set) var offer: RegistrationOffer?
  private var cancelExpiry: () -> Void = {}
  private(set) var listener: RemoteListener?
  private var failure: POSIXError?
  private var cancelRetry: () -> Void = {}
  private var listeners: [UUID: (Change) -> Void] = [:]

  init(
    server: ControlServer, file: RemoteAccessFile, identity: MacIdentity,
    monitor: any TailnetAddressMonitoring,
    peers: TailnetAddress.Range = .tailscale, clock: TimerClock = .continuous,
    date: @escaping () -> Date = Date.init
  ) {
    self.server = server
    self.file = file
    requestLog = RemoteRequestLog(directory: file.directory, date: date)
    self.identity = identity
    self.monitor = monitor
    self.peers = peers
    self.clock = clock
    self.date = date
    contents = try? file.read(macId: identity.id.get())
    if contents?.devices.isEmpty == true { requestLog.forgetAll() }
    requestLog.onChange = { [weak server] in server?.remoteStateDidChange() }
    server.remoteAccess = self
  }

  static func forThisMac() -> RemoteAccess? {
    StateDir.base().map { stateDir in
      RemoteAccess(
        server: .shared, file: RemoteAccessFile(directory: stateDir),
        identity: .current(stateDir: stateDir), monitor: SystemTailnetAddressMonitor())
    }
  }

  var isEnabled: Bool { contents?.isEnabled == true }

  var devices: [RegisteredDevice] { contents?.devices ?? [] }

  var acceptsAnswers: Bool { isEnabled && !devices.isEmpty }

  var canRegister: Bool { contents != nil && (isEnabled || devices.isEmpty) }

  var status: Status {
    if case .failure(let error) = identity.id { return .failed(Self.reason(error)) }
    guard isEnabled || devices.isEmpty else { return .off }
    guard isWanted else { return .noDevice }
    if let listener { return .listening(port: listener.port) }
    guard let failure else { return .noTailnet }
    if failure.code == .EADDRINUSE, let port = contents?.port { return .portInUse(port) }
    return .failed(Self.reason(failure))
  }

  var registrationInfo: RegistrationInfo? {
    guard let contents, let offer, let listener else { return nil }
    return RegistrationInfo(
      macId: contents.macId, macName: identity.name(), host: listener.address.text,
      port: listener.port, macKey: offer.macKey.publicKey, secret: offer.secret,
      expiresAt: offer.expiresAt)
  }

  func addListener(_ listener: @escaping (Change) -> Void) -> UUID {
    let id = UUID()
    listeners[id] = listener
    return id
  }

  func removeListener(_ id: UUID) { listeners[id] = nil }

  func notify(_ change: Change) {
    for listener in listeners.values { listener(change) }
  }

  private static func reason(_ error: POSIXError) -> String {
    String(cString: strerror(error.code.rawValue))
  }

  func start() {
    isStarted = true
    refresh()
  }

  func stop() {
    isStarted = false
    forgetOffer()
    refresh()
    if saveError != nil { saveOrLog() }
  }

  func setEnabled(_ isEnabled: Bool) {
    contents?.isEnabled = isEnabled
    saveOrLog()
    if !isEnabled { forgetOffer() }
    refresh()
  }

  func offerRegistration() {
    guard canRegister else { return }
    if !isEnabled {
      contents?.isEnabled = true
      saveOrLog()
    }
    forgetOffer()
    let offer = RegistrationOffer(date: date(), now: clock.now())
    self.offer = offer
    cancelExpiry = clock.schedule(offer.deadline, .main) { [weak self] in
      MainActor.assumeIsolated { self?.withdrawOffer() }
    }
    refresh()
  }

  func withdrawOffer() {
    guard offer != nil else { return }
    forgetOffer()
    refresh()
  }

  func add(_ device: RegisteredDevice) throws {
    try commit { contents in
      if let index = contents.devices.firstIndex(where: { $0.deviceKey == device.deviceKey }) {
        let push = contents.devices[index].push
        contents.devices[index] = device
        contents.devices[index].push = push
      } else {
        contents.devices.append(device)
      }
    }
    forgetOffer()
    refresh()
    notify(.registered(device))
  }

  func recordConnection(of deviceKey: Data) {
    update(deviceKey) { $0.lastConnectedAt = RemoteTimestamp(date()) }
  }

  func update(_ deviceKey: Data, _ change: (inout RegisteredDevice) -> Void) {
    guard var changed = contents,
      let index = changed.devices.firstIndex(where: { $0.deviceKey == deviceKey })
    else { return }
    change(&changed.devices[index])
    contents = changed
    saveOrLog()
    notify(.status)
  }

  func remove(
    _ deviceKey: Data, beforeDisconnecting reply: ((any Error)?) -> Void = { _ in }
  ) {
    contents?.devices.removeAll { $0.deviceKey == deviceKey }
    saveOrLog()
    reply(saveError)
    server.disconnect(deviceKey: deviceKey)
    if devices.isEmpty { requestLog.forgetAll() } else { requestLog.forget(deviceKey) }
    refresh()
  }

  func isRegistered(_ deviceKey: Data) -> Bool {
    devices.contains { $0.deviceKey == deviceKey }
  }

  func accepts(_ deviceKey: Data) -> Bool { isEnabled && isRegistered(deviceKey) }

  func commit(_ change: (inout RemoteAccessFile.Contents) -> Void) throws {
    guard var changed = contents else { return }
    change(&changed)
    try file.write(changed)
    contents = changed
    saveError = nil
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

  private func forgetOffer() {
    offer = nil
    cancelExpiry()
    cancelExpiry = {}
  }

  private var isWanted: Bool {
    isEnabled && (!devices.isEmpty || offer?.isValid(at: clock.now()) == true)
  }

  private var wantedAddress: TailnetAddress? { isWanted ? monitor.address : nil }

  private func refresh() {
    if isStarted, isEnabled {
      monitor.start { [weak self] in self?.refresh() }
    } else {
      monitor.stop()
    }
    cancelRetry()
    cancelRetry = {}
    failure = nil
    let address = wantedAddress
    if let listener, listener.address != address {
      server.close(listener)
      self.listener = nil
    }
    if let address, listener == nil { listen(at: address) }
    notify(.status)
  }

  private func listen(at address: TailnetAddress) {
    do throws(POSIXError) {
      let listener = try bind(to: address)
      server.startAccepting(from: listener, peers: peers, clock: clock)
      self.listener = listener
    } catch {
      failure = error
      cancelRetry = clock.schedule(clock.now() + Self.retryInterval, .main) { [weak self] in
        MainActor.assumeIsolated { self?.refresh() }
      }
    }
  }

  private func bind(to address: TailnetAddress) throws(POSIXError) -> RemoteListener {
    if let port = contents?.port {
      return try RemoteListener(address: address, port: port, reusesAddress: true)
    }
    for _ in 1..<Self.portAttempts {
      do throws(POSIXError) {
        return try chooseListener(at: address)
      } catch  where error.code == .EADDRINUSE {
        continue
      }
    }
    return try chooseListener(at: address)
  }

  private func chooseListener(at address: TailnetAddress) throws(POSIXError) -> RemoteListener {
    // SO_REUSEADDR を付けると、ほかのアプリが全アドレスで使っている番号でも開けてしまう。
    let listener = try RemoteListener(
      address: address, port: .random(in: Self.ports), reusesAddress: false)
    contents?.port = listener.port
    saveOrLog()
    return listener
  }
}
