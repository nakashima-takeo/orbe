import AppKit
import os

@MainActor
protocol RelayStoring: AnyObject {
  var relay: RelayInstallation? { get }
  var route: RemoteRoute? { get }
  func saveRelay(_ relay: RelayInstallation) throws
  func replaceRelay(with relay: RelayInstallation) throws
  func removeRelay()
}

@MainActor
final class RelayInstaller {
  enum Operation: String {
    case install
    case reinstall
    case uninstall
  }

  enum Step: Equatable {
    case authorizing(isOverdue: Bool)
    case working
  }

  struct Placement: Equatable {
    let kind: Kind
    let isSubdomainNew: Bool
    let route: RemoteRoute?
  }

  enum Outcome: Equatable {
    case placed(Placement)
    case uninstalled
  }

  enum State: Equatable {
    case idle
    case running(Operation, Step)
    case done(Outcome)
    case failed(Operation, RelayFailure, leftover: String? = nil)
  }

  private struct Waiting {
    let job: RelayJob
    let authorization: CloudflareAuthorization
    let receiver: AuthorizationReceiver
    let page: URL
    let cancelLimit: () -> Void
    let activations: [any NSObjectProtocol]
    var cancelOverdue: () -> Void = {}
  }

  static let clientIdKey = "OrbeCloudflareClientID"
  static let connectedApplications = URL(
    string: "https://dash.cloudflare.com/profile/access-management/authorization")

  private static let authorizationLimit: TimeInterval = 10 * 60
  private static let returnLimit: TimeInterval = 60
  private static let workLimit: TimeInterval = 2 * 60
  private static let erasureLimit: TimeInterval = 30
  private static let erasureLimitOnQuit: TimeInterval = 1
  private static let shutdownLimit: TimeInterval = 3
  private static let erasureGaps: [TimeInterval] = [3, 10]
  private static let revocationGaps: [TimeInterval] = [3, 10, 30]

  var onChange: () -> Void = {}
  var bringToFront: () -> Void = {}
  private(set) var state: State = .idle {
    didSet { if state != oldValue { onChange() } }
  }

  private let clientId: String
  private let program: RelayProgram
  private let send: CloudflareTransport.Send
  private let clock: TimerClock
  private let notifications: NotificationCenter
  private var waiting: Waiting?
  private var runs: [UUID: Task<Void, Never>] = [:]
  private var unrevokedUntil: TimerClock.Instant?

  init(
    clientId: String, program: RelayProgram, send: @escaping CloudflareTransport.Send,
    clock: TimerClock = .continuous, notifications: NotificationCenter = .default
  ) {
    self.clientId = clientId
    self.program = program
    self.send = send
    self.clock = clock
    self.notifications = notifications
  }

  static func forThisApp(info: [String: Any]? = Bundle.main.infoDictionary) -> RelayInstaller? {
    guard let clientId = info?[clientIdKey] as? String, let program = RelayProgram.bundled()
    else { return nil }
    return RelayInstaller(clientId: clientId, program: program, send: CloudflareTransport.make())
  }

  var needsManualRevocation: Bool { unrevokedUntil.map { clock.now() < $0 } ?? false }

  func hasNewProgram(for relay: RelayInstallation) -> Bool { relay.programHash != program.hash }

  func start(_ operation: Operation, for store: any RelayStoring, language: Language) {
    if case .running = state { return }
    do {
      guard let target = try RelayJob.Target(operation, store.relay) else { return }
      try authorize(
        RelayJob(
          operation: operation, target: target, store: store, program: program, clock: clock),
        language: language)
    } catch {
      fail(operation, error)
    }
  }

  func reopenPage() {
    if let waiting { ExternalOpener.open(waiting.page) }
  }

  func leave() {
    endWaiting()
    if case .running(_, .working) = state { return }
    state = .idle
  }

  func beginShutdown() -> Task<Void, Never>? {
    leave()
    guard !runs.isEmpty else { return nil }
    let runs = Array(runs.values)
    for run in runs { run.cancel() }
    let (ended, continuation) = AsyncStream.makeStream(of: Void.self)
    let cancelLimit = clock.schedule(clock.now() + Self.shutdownLimit, .main) {
      continuation.finish()
    }
    Task {
      for run in runs { await run.value }
      continuation.finish()
    }
    return Task {
      for await _ in ended {}
      cancelLimit()
    }
  }

  private func authorize(_ job: RelayJob, language: Language) throws {
    let authorization = CloudflareAuthorization(clientId: clientId)
    let receiver: AuthorizationReceiver
    do {
      receiver = try AuthorizationReceiver(
        state: authorization.state, language: language, clock: clock
      ) { [weak self] in self?.receive($0, for: authorization) }
    } catch {
      Log.remote.error(
        "cannot wait for the authorization: \(Log.errorSummary(error), privacy: .public)")
      throw RelayFailure.receiverFailed(error.localizedDescription)
    }
    guard let page = authorization.page(returningTo: receiver.redirectURI) else {
      receiver.close()
      throw URLError(.badURL)
    }
    let operation = job.operation
    waiting = Waiting(
      job: job, authorization: authorization, receiver: receiver, page: page,
      cancelLimit: clock.schedule(clock.now() + Self.authorizationLimit, .main) { [weak self] in
        MainActor.assumeIsolated {
          self?.endWaiting()
          self?.fail(operation, RelayFailure.authorizationTimedOut)
        }
      },
      activations: [
        observe(NSApplication.didBecomeActiveNotification) { $0.awaitResult(of: operation) },
        observe(NSApplication.didResignActiveNotification) { $0.waiting?.cancelOverdue() },
      ])
    state = .running(operation, .authorizing(isOverdue: false))
    ExternalOpener.open(page)
  }

  private func observe(
    _ name: Notification.Name, _ action: @escaping @MainActor (RelayInstaller) -> Void
  ) -> any NSObjectProtocol {
    notifications.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
      MainActor.assumeIsolated { self.map(action) }
    }
  }

  // 許可の結果は、利用者がブラウザーから戻る前に届く。戻ってしばらく待っても届かなければ、許可を受け取れていない。
  private func awaitResult(of operation: Operation) {
    waiting?.cancelOverdue()
    let limit = clock.now() + Self.returnLimit
    waiting?.cancelOverdue = clock.schedule(limit, .main) { [weak self] in
      MainActor.assumeIsolated {
        self?.state = .running(operation, .authorizing(isOverdue: true))
      }
    }
  }

  private func endWaiting() {
    guard let waiting else { return }
    waiting.receiver.close()
    waiting.cancelLimit()
    waiting.cancelOverdue()
    for activation in waiting.activations { notifications.removeObserver(activation) }
    self.waiting = nil
  }

  private func receive(_ result: [URLQueryItem], for authorization: CloudflareAuthorization) {
    guard let waiting, waiting.authorization.state == authorization.state else { return }
    endWaiting()
    let operation = waiting.job.operation
    do {
      let code = try CloudflareAuthorization.code(in: result)
      state = .running(operation, .working)
      begin(waiting.job, authorization, code, waiting.receiver.redirectURI)
    } catch {
      fail(operation, error)
    }
    bringToFront()
  }

  private func begin(
    _ job: RelayJob, _ authorization: CloudflareAuthorization, _ code: String,
    _ redirectURI: String
  ) {
    let id = UUID()
    runs[id] = Task {
      await perform(job, authorization, code, redirectURI)
      runs[id] = nil
    }
  }

  private func perform(
    _ job: RelayJob, _ authorization: CloudflareAuthorization, _ code: String,
    _ redirectURI: String
  ) async {
    let (operation, send) = (job.operation, send)
    let deadline = clock.now() + Self.workLimit
    let token: CloudflareToken
    do {
      token = try await limited(until: deadline) {
        try await authorization.token(for: code, returnedTo: redirectURI, by: send)
      }
    } catch {
      fail(operation, error)
      if (error as? CloudflareRejection)?.isDefinite != true {
        reportUnrevoked(
          until: clock.now() + CloudflareAuthorization.defaultLifetime, because: error)
      }
      return
    }
    let expiry = clock.now() + token.lifetime
    let api = CloudflareAPI(token: token, send: send)
    do {
      let outcome = try await limited(until: deadline) { try await job.run(with: api) }
      state = .done(outcome)
    } catch let unfinished as RelayJob.Unfinished {
      let isErased = await erase(unfinished, with: api)
      fail(operation, unfinished.reason, leftover: isErased ? nil : unfinished.worker)
    } catch {
      fail(operation, error)
    }
    do {
      try await retry(after: Self.revocationGaps, until: expiry) {
        try await authorization.revoke(token, by: send)
        return true
      }
    } catch {
      reportUnrevoked(until: expiry, because: error)
    }
  }

  private func reportUnrevoked(until expiry: TimerClock.Instant, because error: any Error) {
    Log.remote.error(
      "cannot revoke the authorization: \(Log.errorSummary(error), privacy: .public)")
    unrevokedUntil = expiry
    onChange()
  }

  private func fail(_ operation: Operation, _ error: any Error, leftover: String? = nil) {
    Log.remote.error(
      """
      relay \(operation.rawValue, privacy: .public): \
      \(Log.errorSummary(error), privacy: .public)
      """)
    state = .failed(operation, RelayFailure(error), leftover: leftover)
  }

  // 置く要求の応答が届かなかったときは、消す要求より後に置かれることがある。無いと返っても、間を空けて確かめる。
  private func erase(_ unfinished: RelayJob.Unfinished, with api: CloudflareAPI) async -> Bool {
    do {
      try await retry(
        after: Self.erasureGaps, until: clock.now() + Self.erasureLimit,
        limitOnQuit: Self.erasureLimitOnQuit
      ) {
        try await api.deleteWorker(unfinished.worker, in: unfinished.account)
      }
      return true
    } catch {
      Log.remote.error(
        "cannot delete the unfinished relay: \(Log.errorSummary(error), privacy: .public)")
      return false
    }
  }

  private func limited<Value>(
    until deadline: TimerClock.Instant, _ body: @escaping @MainActor () async throws -> Value
  ) async throws -> Value {
    let task = Task { try await body() }
    let cancelLimit = clock.schedule(deadline, .main) { task.cancel() }
    defer { cancelLimit() }
    return try await withTaskCancellationHandler {
      try await task.value
    } onCancel: {
      task.cancel()
    }
  }

  // attempt が true を返すまで、間を空けてくり返す。最後の失敗だけを投げる。
  // 終了の準備は、やり直しまでの待ちを止める。送った要求は、limitOnQuit を渡したときだけ、その時間で止める。
  private func retry(
    after gaps: [TimeInterval], until deadline: TimerClock.Instant,
    limitOnQuit: TimeInterval? = nil, _ attempt: @escaping @MainActor () async throws -> Bool
  ) async throws {
    var gaps = gaps[...]
    while true {
      let task = Task { try await attempt() }
      let cancelLimit = clock.schedule(deadline, .main) { task.cancel() }
      let result = await withTaskCancellationHandler {
        await task.result
      } onCancel: { [clock] in
        guard let limitOnQuit else { return }
        _ = clock.schedule(clock.now() + limitOnQuit, .main) { task.cancel() }
      }
      cancelLimit()
      if case .success(true) = result { return }
      guard let gap = gaps.popFirst(), !Task.isCancelled, clock.now() + gap < deadline else {
        _ = try result.get()
        return
      }
      await clock.pause(for: gap)
    }
  }
}

extension RelayInstaller.Placement {
  enum Kind {
    case new
    case replacement
    case updated
    case moved
  }
}
