import CryptoKit
import Darwin
import Foundation
import OrbeRemoteWire
import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class FakeTailnetAddressMonitor: TailnetAddressMonitoring {
  private(set) var address: TailnetAddress?
  private(set) var isWatching = false
  private var current: TailnetAddress?
  private var onChange: () -> Void = {}

  init(_ address: TailnetAddress?) { current = address }

  func readOnce() -> TailnetAddress? { current }

  func start(onChange: @escaping () -> Void) {
    self.onChange = onChange
    isWatching = true
    address = current
  }

  func stop() {
    isWatching = false
    address = nil
  }

  func change(to address: TailnetAddress?) {
    current = address
    guard isWatching else { return }
    self.address = address
    onChange()
  }
}

@MainActor
final class FakeNetwork {
  private var onChange: (@MainActor () -> Void)?

  var watch: NetworkWatch {
    NetworkWatch { onChange in
      self.onChange = onChange
      return { self.onChange = nil }
    }
  }

  func change() { onChange?() }
}

@MainActor
final class RemoteMac {
  static let loopback = TailnetAddress(in6addr_loopback)
  nonisolated static let loopbackRange = TailnetAddress.Range(
    prefix: Array(repeating: 0, count: 15) + [1])
  static let date = Date(timeIntervalSince1970: 1_798_693_950.123)

  let server: ControlServer
  let target = FakeControlTarget()
  let clock = ManualClock()
  let monitor = FakeTailnetAddressMonitor(RemoteMac.loopback)
  let network = FakeNetwork()
  let file: RemoteAccessFile
  let access: RemoteAccess
  private var clients: [WireClient] = []

  init(
    id: Result<UUID, POSIXError> = .success(UUID()), directory: URL = TestScratch.caseDir,
    peers: TailnetAddress.Range = RemoteMac.loopbackRange,
    server: ControlServer = ControlServer(stateDir: nil), offersRelay: Bool = false,
    makeMacKey: @escaping () throws -> MacKey = RemoteMac.makeMacKey,
    checkMacKey: @escaping (MacKey) throws -> Void = { try $0.check() },
    makeRelayChannel: @escaping RelayChannel.Make = RelayChannel.init(to:allowing:)
  ) {
    self.server = server
    file = RemoteAccessFile(directory: directory, checkKey: checkMacKey)
    access = RemoteAccess(
      server: server, file: file, identity: MacIdentity(id: id, name: { "書斎の Mac" }),
      monitor: monitor, network: network.watch, peers: peers, offersRelay: offersRelay,
      clock: clock.makeTimers().clock, date: { Self.date },
      makeMacKey: makeMacKey, makeRelayChannel: makeRelayChannel)
    server.connect(target)
    access.start()
  }

  nonisolated static func makeMacKey() -> MacKey { .file(P256.KeyAgreement.PrivateKey()) }

  func stop() {
    clients.forEach { $0.teardown() }
    access.stop()
    server.stop()
  }

  var port: UInt16? {
    guard case .listening(let port) = access.status else { return nil }
    return port
  }

  func connect(file: StaticString = #filePath, line: UInt = #line) throws -> WireClient {
    let wire = WireClient(fd: try descriptor(file: file, line: line))
    clients.append(wire)
    return wire
  }

  func connect(
    _ device: RemoteDevice, by secret: RegistrationSecret, macKey: PeerPublicKey? = nil,
    file: StaticString = #filePath, line: UInt = #line
  ) throws -> RemoteWire {
    let macKey = try XCTUnwrap(macKey ?? device.info?.macKey, file: file, line: line)
    let clock = access.remoteClock
    let wire = RemoteWire(
      fd: try descriptor(file: file, line: line),
      handshake: try DeviceHandshake(
        deviceKey: device.key, macKey: macKey, secret: secret, queue: .main, now: { clock.now }),
      clock: clock)
    clients.append(wire)
    return wire
  }

  private func descriptor(file: StaticString, line: UInt) throws -> Int32 {
    try TCP.connect(
      to: "::1", port: XCTUnwrap(port, "待ち受けていない: \(access.status)", file: file, line: line))
  }

  func offer(
    by route: RemoteRoute? = nil, file: StaticString = #filePath, line: UInt = #line
  ) throws -> RegistrationInfo {
    access.offerRegistration(by: route)
    pumpMain(
      until: { access.offer != nil }, "登録の情報が出ない: \(access.status)", file: file, line: line)
    return try XCTUnwrap(access.registrationInfo, file: file, line: line)
  }

  struct Opening {
    let wire: RemoteWire
    let confirmation: DeviceConfirmation
    let linkSecret: RegistrationSecret
  }

  struct Proposal {
    let wire: RemoteWire
    let device: RemoteDevice
    let code: ConfirmationCode
  }

  var pending: PendingRegistration? { access.offer?.pending }

  func propose(
    _ device: RemoteDevice = RemoteDevice(), with info: RegistrationInfo,
    file: StaticString = #filePath, line: UInt = #line
  ) throws -> Proposal {
    let opening = try begin(device, with: info, file: file, line: line)
    let (nonce, code) = try reveal(opening, file: file, line: line)
    try opening.wire.send("confirm", RegistrationNonce(nonce: nonce))
    pumpMain(until: { pending?.candidate?.code == code }, "番号が出ない", file: file, line: line)
    var device = device
    (device.info, device.linkSecret) = (info, opening.linkSecret)
    return Proposal(wire: opening.wire, device: device, code: code)
  }

  // 番号の計算に使う乱数を受け取るところまで進める。
  func begin(
    _ device: RemoteDevice, with info: RegistrationInfo, file: StaticString = #filePath,
    line: UInt = #line
  ) throws -> Opening {
    let wire = try connect(device, by: info.secret, macKey: info.macKey, file: file, line: line)
    let session = try wire.secure(file: file, line: line)
    let confirmation = try XCTUnwrap(DeviceConfirmation(session), file: file, line: line)
    try wire.send(
      "register", RegistrationRequest(name: device.name, commit: confirmation.commit))
    return Opening(
      wire: wire, confirmation: confirmation,
      linkSecret: try XCTUnwrap(session.linkSecret, file: file, line: line))
  }

  func reveal(
    _ opening: Opening, file: StaticString = #filePath, line: UInt = #line
  ) throws -> (nonce: Data, code: ConfirmationCode) {
    let answer: RegistrationReply = try opening.wire.nextReply(file: file, line: line)
    return try XCTUnwrap(
      opening.confirmation.reveal(after: answer.nonce, recording: {}), file: file, line: line)
  }

  func approve(file: StaticString = #filePath, line: UInt = #line) throws {
    access.approve(try XCTUnwrap(pending?.candidate, "番号が出ていない", file: file, line: line))
  }

  func register(_ device: RemoteDevice = RemoteDevice()) throws -> RemoteDevice {
    let proposal = try propose(device, with: offer())
    try approve()
    let _: HelloReply = try proposal.wire.nextReply()
    hangUp(proposal.wire)
    return proposal.device
  }

  private func hangUp(_ client: WireClient) {
    let rest = connectionCount - 1
    client.teardown()
    pumpMain(until: { connectionCount == rest }, "切った接続が残る")
  }

  var connectionCount: Int { server.queue.sync { server.connections.count } }

  func dial(
    _ device: RemoteDevice, file: StaticString = #filePath, line: UInt = #line
  ) throws -> RemoteWire {
    let secret = try XCTUnwrap(device.linkSecret, file: file, line: line)
    return try connect(device, by: secret, file: file, line: line)
  }

  func signIn(
    _ device: RemoteDevice, file: StaticString = #filePath, line: UInt = #line
  ) throws -> RemoteWire {
    let wire = try dial(device, file: file, line: line)
    _ = try wire.secure(file: file, line: line)
    let _: HelloReply = try wire.reply(to: "hello", file: file, line: line)
    return wire
  }

  // つながったまま時間を進める。両側が確認を受け取る前に進めると、確認が返らない接続として切れる。
  func pass(_ seconds: TimeInterval, keeping wire: RemoteWire) throws {
    let end = clock.timerNow + seconds
    while clock.timerNow < end {
      try settle(wire)
      clock.advance(by: min(5, end - clock.timerNow))
    }
  }

  // 送った内容の確認が、両側とも済むまで待つ。
  func settle(_ wire: RemoteWire) throws {
    try wire.exchange(until: {
      let waits = connectionWaits
      return !waits.isEmpty && waits.allSatisfy { (1...5).contains($0) }
    })
  }

  // 返っていない確認の期限は 5 秒より先で、次に求める時刻は 5 秒以内。
  private var connectionWaits: [Int] {
    var deadlines = clock.scheduled.map(\.deadline)
    if let offer = access.offer, let index = deadlines.firstIndex(of: offer.deadline) {
      deadlines.remove(at: index)
    }
    return deadlines.map { Int(($0 - clock.timerNow).rounded()) }
  }
}

extension RemoteRequestLog.Progress {
  static func observing(
    save: @escaping @MainActor (Reply) -> Void = { _ in },
    setTitle: @escaping @MainActor (String) -> Void = { _ in },
    confirmStart: @escaping @MainActor () -> Void = {}
  ) -> Self { Self(save: save, setTitle: setTitle, confirmStart: confirmStart) }
}

extension RemoteListener {
  // 前の接続が残る番号は使えないので、使える番号に当たるまで選び直す。
  static func forTest() throws -> RemoteListener {
    for _ in 0..<20 {
      if let listener = try? RemoteListener(
        address: RemoteMac.loopback, port: .random(in: 40_000...49_151), reusesAddress: false)
      {
        return listener
      }
    }
    throw POSIXError(.EADDRINUSE)
  }
}

enum TCP {
  static func connect(to host: String, port: UInt16) throws -> Int32 {
    var hints = addrinfo()
    hints.ai_flags = AI_NUMERICHOST
    hints.ai_socktype = SOCK_STREAM
    var found: UnsafeMutablePointer<addrinfo>?
    let status = getaddrinfo(host, "\(port)", &hints, &found)
    let address = try XCTUnwrap(found?.pointee, "getaddrinfo: \(status)")
    defer { freeaddrinfo(found) }
    let descriptor = socket(address.ai_family, address.ai_socktype, 0)
    guard descriptor >= 0,
      Darwin.connect(descriptor, address.ai_addr, address.ai_addrlen) == 0
    else {
      let error = POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
      if descriptor >= 0 { close(descriptor) }
      throw error
    }
    return descriptor
  }

  static func isRefused(host: String = "::1", port: UInt16) -> Bool {
    do {
      close(try connect(to: host, port: port))
      return false
    } catch {
      return (error as? POSIXError)?.code == .ECONNREFUSED
    }
  }
}
