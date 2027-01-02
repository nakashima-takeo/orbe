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

  private static let ports: ClosedRange<UInt16> = 40_000...49_151
  private static let portAttempts = 20
  private static let retryInterval: TimeInterval = 10

  let identity: MacIdentity
  let clock: TimerClock
  let remoteClock: RemoteClock
  let date: () -> Date
  let requestLog: RemoteRequestLog

  let server: ControlServer
  let expectedPeers: ExpectedPeers
  private let file: RemoteAccessFile
  private let monitor: any TailnetAddressMonitoring
  let peers: TailnetAddress.Range
  private let makeMacKey: () throws -> MacKey
  private var isStarted = false
  private(set) var contents: RemoteAccessFile.Contents? {
    didSet { expectedPeers.update(contents, offer) }
  }
  private(set) var saveError: (any Error)?
  var registration: Registration? {
    didSet { expectedPeers.update(contents, offer) }
  }
  let visitorCount = OSAllocatedUnfairLock(initialState: 0)
  var visitors: [RemoteVisitor] = []
  var cancelExpiry: () -> Void = {}
  private(set) var listener: RemoteListener?
  private var failure: POSIXError?
  private var cancelRetry: () -> Void = {}
  private var listeners: [UUID: () -> Void] = [:]

  init(
    server: ControlServer, file: RemoteAccessFile, identity: MacIdentity,
    monitor: any TailnetAddressMonitoring,
    peers: TailnetAddress.Range = .tailscale, clock: TimerClock = .continuous,
    date: @escaping () -> Date = Date.init,
    makeMacKey: @escaping () throws -> MacKey = MacKey.make
  ) {
    self.server = server
    self.file = file
    requestLog = RemoteRequestLog(directory: file.directory, date: date)
    self.identity = identity
    self.monitor = monitor
    self.peers = peers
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

  var endpoint: String? {
    listener.map { RemoteEndpoint.text(host: $0.address.text, port: $0.port) }
  }

  var registrationInfo: RegistrationInfo? {
    guard let contents, let macKey = contents.macKey, let offer, let listener else { return nil }
    return RegistrationInfo(
      macId: contents.macId, macName: identity.name(), host: listener.address.text,
      port: listener.port, macKey: macKey.publicKey, secret: offer.secret,
      expiresAt: offer.expiresAt)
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

  private static func reason(_ error: POSIXError) -> String {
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

  func offerRegistration() {
    guard canRegister else { return }
    endOffer(with: nil, answering: ControlError(.registrationExpired))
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
    contents?.isEnabled = true
    saveOrLog()
    let offer = RegistrationOffer(date: date(), now: clock.now())
    registration = .offered(offer)
    cancelExpiry = clock.schedule(offer.deadline, .main) { [weak self] in
      MainActor.assumeIsolated {
        self?.endOffer(with: .ended(.expired), answering: ControlError(.registrationExpired))
        self?.refresh()
      }
    }
    refresh()
  }

  func update(_ deviceKey: Data, _ change: (inout RegisteredDevice) -> Void) {
    guard var changed = contents,
      let index = changed.devices.firstIndex(where: { $0.deviceKey == deviceKey })
    else { return }
    change(&changed.devices[index])
    contents = changed
    saveOrLog()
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

  private var isWanted: Bool {
    isEnabled && (!devices.isEmpty || validOffer != nil)
  }

  private var wantedAddress: TailnetAddress? { isWanted ? monitor.address : nil }

  func refresh() {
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
      listener.close()
      self.listener = nil
      if listener.address != monitor.address { disconnectAll() }
    }
    if let address, listener == nil { listen(at: address) }
    notify()
  }

  private func listen(at address: TailnetAddress) {
    do throws(POSIXError) {
      let listener = try bind(to: address)
      accept(from: listener)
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
