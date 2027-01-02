import Foundation
import Observation
import OrbeRemoteWire

struct GreetedConnection {
  let connection: MacConnection
  let reply: HelloReply
  let repliedAt: Date
}

// 両方の画面に出した番号を、利用者が Mac とデバイスのそれぞれで認めるまで、登録を保存しない。
@MainActor @Observable
public final class MacRegistration {
  private struct Proposal {
    let mac: RegisteredMac
    let connection: MacConnection
    let nonce: Data
    let code: String
  }

  private static let refusalLimit = 2

  public private(set) var code: String?
  public private(set) var isAccepted = false

  @ObservationIgnored private let info: RegistrationInfo
  @ObservationIgnored private let known: RegisteredMac?
  @ObservationIgnored private let deviceName: String
  @ObservationIgnored private let key: DeviceKey
  @ObservationIgnored private var reveals: RevealCount
  @ObservationIgnored private let save: (RevealCount) throws -> Void
  @ObservationIgnored private let tailnet: TailnetInterface
  @ObservationIgnored private let access: KeyAccess
  @ObservationIgnored private let clock: SteadyClock
  @ObservationIgnored private let date: () -> Date
  @ObservationIgnored private let changes = AsyncStream.makeStream(
    of: Void.self, bufferingPolicy: .bufferingNewest(1))
  @ObservationIgnored private var work: Task<Result<MacLink, RegistrationFailure>, Never>?
  @ObservationIgnored private var connection: MacConnection?
  @ObservationIgnored private(set) var isApproved = false
  @ObservationIgnored private var isSuspended = false
  @ObservationIgnored private var ending: RegistrationFailure?

  public init(
    _ info: RegistrationInfo, known: RegisteredMac?, deviceName: String, key: DeviceKey,
    reveals: RevealCount?, saving save: @escaping (RevealCount) throws -> Void,
    tailnet: TailnetInterface = .tailscale, access: KeyAccess = .always,
    clock: any Clock<Duration> = ContinuousClock(), date: @escaping () -> Date = { Date() }
  ) {
    self.info = info
    self.known = known.flatMap { $0.id == info.macId && $0.macKey == info.macKey ? $0 : nil }
    self.deviceName = deviceName
    self.key = key
    let registrationId = info.secret.registrationId
    self.reveals =
      reveals.flatMap { $0.registrationId == registrationId ? $0 : nil }
      ?? RevealCount(registrationId: registrationId)
    self.save = save
    self.tailnet = tailnet
    self.access = access
    self.clock = SteadyClock(clock)
    self.date = date
  }

  public func run() async throws(RegistrationFailure) -> MacLink {
    let work = Task { () async -> Result<MacLink, RegistrationFailure> in
      do throws(RegistrationFailure) { return .success(try await register()) } catch {
        return .failure(error)
      }
    }
    self.work = work
    let result = await work.value
    code = nil
    if let ending {
      if case .success(let link) = result { link.close() }
      throw ending
    }
    if case .failure = result { connection?.close() }
    return try result.get()
  }

  public func accept(_ code: String) {
    guard self.code == code, ending == nil else { return }
    isAccepted = true
    changes.continuation.yield()
  }

  public func reject(_ code: String) async {
    guard self.code == code, !isAccepted, ending == nil else { return }
    reveals.useUp()
    try? save(reveals)
    ending = .rejected
    work?.cancel()
    if isApproved, let connection {
      // 相手が本物の Mac なら、Mac に残った登録が消える。
      let timeout = clock.run(after: MacLink.connectionTimeout) { connection.close() }
      try? await connection.unregister()
      timeout.cancel()
    }
    connection?.close()
  }

  public func cancel() {
    guard ending == nil else { return }
    ending = .cancelled
    work?.cancel()
    connection?.close()
  }

  public func suspend() {
    isSuspended = true
    connection?.close()
  }

  public func resume() {
    isSuspended = false
    changes.continuation.yield()
  }

  private func register() async throws(RegistrationFailure) -> MacLink {
    if let link = try await changeEndpoint() { return link }
    while true {
      let proposal = try await propose()
      guard let approval = try await approval(of: proposal) else {
        (code, isAccepted) = (nil, false)
        continue
      }
      isApproved = true
      while !isAccepted { try await waitForChange() }
      return follow(approval, to: proposal.mac)
    }
  }

  private func follow(_ greeted: GreetedConnection, to mac: RegisteredMac) -> MacLink {
    let link = MacLink(
      mac, key: key, tailnet: tailnet, access: access, clock: clock, date: date)
    link.resume(following: greeted)
    return link
  }

  // 登録が Mac に残っていれば、宛先だけを替える。Mac が断ったら nil を返し、登録からやり直す。
  private func changeEndpoint() async throws(RegistrationFailure) -> MacLink? {
    guard var mac = known else { return nil }
    mac.endpoint = info.endpoint
    try await waitUntilReady()
    guard info.endpoint.canBeTried(on: tailnet) else { throw .unreachable(.noTailnet) }
    guard let connection = open(mac.destination) else { throw .unreachable(.macUnreachable) }
    let deadline = clock.now + MacLink.connectionTimeout
    let timeout = clock.run(after: MacLink.connectionTimeout) { connection.close() }
    defer { timeout.cancel() }
    do throws(MacConnection.SecuringFailure) { _ = try await connection.secure() } catch {
      if error == .turnedAway || error == .unreachable(.notRegistered) { return nil }
      throw .unreachable(error.reason(connectingTo: info.endpoint))
    }
    let reply: HelloReply
    do throws(MacConnection.CallFailure) {
      reply = try await connection.call(.hello, Nothing())
    } catch {
      if case .lost = error, clock.now < deadline { return nil }
      throw RegistrationFailure(error, hasExpired: false)
    }
    guard reply.macId == info.macId, reply.endpoint == info.endpoint.text else {
      // 応えたのは本物の Mac なので、解除を送ると、正しい登録まで消える。
      throw .endpointNotChanged
    }
    return follow(
      GreetedConnection(connection: connection, reply: reply, repliedAt: date()), to: mac)
  }

  private func propose() async throws(RegistrationFailure) -> Proposal {
    guard !reveals.hasReachedLimit else { throw .expired }
    guard info.endpoint.canBeTried(on: tailnet) else { throw .unreachable(.noTailnet) }
    try await waitUntilReady()
    guard let connection = open(RegisteredMac(info, linkSecret: info.secret).destination) else {
      throw .unreachable(.macUnreachable)
    }
    let timeout = clock.run(after: MacLink.connectionTimeout) { connection.close() }
    defer { timeout.cancel() }
    let session: SecureSession
    do throws(MacConnection.SecuringFailure) { session = try await connection.secure() } catch {
      if case (.turnedAway, .tailscale) = (error, info.endpoint) { throw .expired }
      throw RegistrationFailure(
        error.reason(connectingTo: info.endpoint), hasExpired: hasExpired)
    }
    guard let linkSecret = session.linkSecret, let confirmation = DeviceConfirmation(session)
    else { throw failure(.lost) }
    let answer: RegistrationReply
    do throws(MacConnection.CallFailure) {
      answer = try await connection.call(
        .register, RegistrationRequest(name: deviceName, commit: confirmation.commit))
    } catch { throw failure(error) }
    guard answer.macId == info.macId, answer.endpoint == info.endpoint.text else {
      throw .infoMismatch
    }
    guard
      let (nonce, code) = try confirmation.reveal(
        after: answer.nonce, recording: recordReveal)
    else { throw .unreachable(.noResponse) }
    return Proposal(
      mac: RegisteredMac(info, linkSecret: linkSecret), connection: connection, nonce: nonce,
      code: code.digits)
  }

  private func recordReveal() throws(RegistrationFailure) {
    var reveals = reveals
    reveals.add()
    do { try save(reveals) } catch { throw .notSavedOnDevice }
    self.reveals = reveals
  }

  // 番号を出した後に切れたら、同じ番号のままつなぎ直す。続けて断られたら、番号が Mac に届いていないか、登録の情報が無効になっている。
  private func approval(
    of proposal: Proposal
  ) async throws(RegistrationFailure) -> GreetedConnection? {
    code = proposal.code
    var connection = proposal.connection
    var reply: Result<HelloReply, MacConnection.CallFailure> = await connection.reply(
      to: .confirm, RegistrationNonce(nonce: proposal.nonce))
    var refusals = 0
    while true {
      switch reply {
      case .success(let reply):
        return GreetedConnection(connection: connection, reply: reply, repliedAt: date())
      case .failure(.lost): break
      case .failure(let error): throw failure(error)
      }
      guard !hasExpired else { throw .expired }
      try? await clock.sleep(for: MacLink.quickRetryInterval)
      try await waitUntilReady()
      guard info.endpoint.canBeTried(on: tailnet), let next = open(proposal.mac.destination)
      else { continue }
      do throws(MacConnection.SecuringFailure) {
        try await secure(next)
      } catch {
        refusals = error.isRefusal ? refusals + 1 : 0
        guard refusals == Self.refusalLimit else { continue }
        // 登録の情報が有効な間、Mac は待ち受けをやめない。
        if error == .notListening { throw .expired }
        return nil
      }
      refusals = 0
      connection = next
      reply = await connection.reply(to: .hello, Nothing())
    }
  }

  private func secure(
    _ connection: MacConnection
  ) async throws(MacConnection.SecuringFailure) {
    let timeout = clock.run(after: MacLink.connectionTimeout) { connection.close() }
    defer { timeout.cancel() }
    _ = try await connection.secure()
  }

  private func open(_ destination: MacConnection.Destination) -> MacConnection? {
    connection = .open(to: destination, key: key, clock: clock)
    return connection
  }

  private var hasExpired: Bool { info.expiresAt.date <= date() }

  private func failure(_ failure: MacConnection.CallFailure) -> RegistrationFailure {
    RegistrationFailure(failure, hasExpired: hasExpired)
  }

  private func waitUntilReady() async throws(RegistrationFailure) {
    while true {
      if Task.isCancelled { throw .cancelled }
      if isSuspended {
        try await waitForChange()
      } else if !access.isAllowed() {
        await access.wait()
      } else {
        return
      }
    }
  }

  private func waitForChange() async throws(RegistrationFailure) {
    for await _ in changes.stream { return }
    throw .cancelled
  }
}
