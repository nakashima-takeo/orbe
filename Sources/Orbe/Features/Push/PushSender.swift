import Foundation
import OrbeRemoteWire

@MainActor
final class PushSender {
  private struct Delivery: Hashable {
    let deviceKey: Data
    let noticeId: String
  }

  private struct Retry {
    let delay: TimeInterval
    let deadline: TimerClock.Instant
  }

  private static let firstRetryDelay: TimeInterval = 10
  private static let longestRetryDelay: TimeInterval = 300
  private static let serverFailureDelay: TimeInterval = 15 * 60

  private let session: SessionController
  private let access: RemoteAccess
  private let keys: PushKeyStore
  private let teamId: String?
  private var client: APNsClient?
  private var isStarted = false
  private var needsRefresh = false
  private var sending: Set<Data> = []
  private var retries: [Delivery: Retry] = [:]
  private var cancelRetry: () -> Void = {}

  init(
    session: SessionController, access: RemoteAccess, keys: PushKeyStore,
    teamId: String? = RemoteApp.teamId
  ) {
    self.session = session
    self.access = access
    self.keys = keys
    self.teamId = teamId
    client = makeClient()
    _ = access.addListener { [weak self] in self?.setNeedsRefresh() }
    keys.onChange = { [weak self] in self?.keyDidChange() }
    session.onAttentionUpdated = { [weak self] in
      MainActor.assumeIsolated { self?.setNeedsRefresh() }
    }
  }

  func start() {
    isStarted = true
    setNeedsRefresh()
  }

  func stop() {
    isStarted = false
    cancelRetry()
  }

  private func makeClient() -> APNsClient? {
    guard let key = keys.key, let teamId else { return nil }
    return APNsClient(key: key, teamId: teamId, clock: access.clock, date: access.date)
  }

  private func keyDidChange() {
    client = makeClient()
    retries = [:]
    for device in access.devices where device.push?.failure?.isKeyRejected == true {
      access.updatePush(of: device.deviceKey) { $0.failure = nil }
    }
    setNeedsRefresh()
  }

  private func setNeedsRefresh() {
    guard isStarted, !needsRefresh else { return }
    needsRefresh = true
    DispatchQueue.main.async { [weak self] in
      MainActor.assumeIsolated { self?.refresh() }
    }
  }

  private func refresh() {
    needsRefresh = false
    cancelRetry()
    guard isStarted, access.isEnabled, !isStoppedByRelay, let client else { return }
    let notices = session.pushNotices
    // 別の会話の報告で待ちが途切れても、確認は出たままのことがある。
    let current = Set(notices.map(\.id) + session.openRequests.map(\.id))
    retries = retries.filter { current.contains($0.key.noticeId) }
    for device in access.devices {
      guard let push = device.push else { continue }
      if !push.sent.isSubset(of: current) {
        access.updatePush(of: device.deviceKey) { $0.sent.formIntersection(current) }
      }
      let unsent = notices.filter { !$0.isWatched && !push.sent.contains($0.id) }
      sendNext(of: unsent, to: device, with: client)
    }
    scheduleRetry()
  }

  // 中継を削除すれば、Mac に触れられない外出先からでも、なくしたデバイスへの通知を止められるようにする。
  private var isStoppedByRelay: Bool {
    access.contents?.route == .relay && access.relay?.isMissing == true
  }

  private func sendNext(
    of notices: [PushNotice], to device: RegisteredDevice, with client: APNsClient
  ) {
    let deviceKey = device.deviceKey
    guard !sending.contains(deviceKey), let push = device.push, let destination = push.destination,
      push.failure?.stopsSending != true, let macId = access.contents?.macId
    else { return }
    let now = access.clock.now()
    let next = notices.first { notice in
      retries[Delivery(deviceKey: deviceKey, noticeId: notice.id)].map { $0.deadline <= now }
        ?? true
    }
    guard let next else { return }
    sending.insert(deviceKey)
    let request = Result {
      try next.request(
        to: destination, from: macId, named: access.identity.name(), at: access.date(),
        localization: session.localization)
    }
    let delivery = Delivery(deviceKey: deviceKey, noticeId: next.id)
    Task {
      let result: APNsResult
      switch request {
      case .success(let request): result = await client.send(request)
      case .failure(let error): result = .undeliverable(reason: error.localizedDescription)
      }
      finish(delivery, to: destination, by: client, with: result)
    }
  }

  private func finish(
    _ delivery: Delivery, to destination: PushDestination, by client: APNsClient,
    with result: APNsResult
  ) {
    sending.remove(delivery.deviceKey)
    record(result, of: delivery, to: destination, by: client)
    setNeedsRefresh()
  }

  private func record(
    _ result: APNsResult, of delivery: Delivery, to destination: PushDestination,
    by client: APNsClient
  ) {
    let now = RemoteTimestamp(access.date())
    switch result {
    case .sent:
      retries[delivery] = nil
      access.updatePush(of: delivery.deviceKey) {
        $0.sent.insert(delivery.noticeId)
        $0.lastSentAt = now
        $0.failure = nil
      }
    case .undeliverable(let reason):
      access.updatePush(of: delivery.deviceKey) {
        $0.sent.insert(delivery.noticeId)
        $0.failure = .init(reason: reason, at: now)
      }
    case .tokenExpired(let reason), .keyRejected(let reason):
      guard client === self.client else { return }
      access.updatePush(of: delivery.deviceKey) {
        $0.failure = .init(reason: reason, isKeyRejected: true, stopsSending: true, at: now)
      }
    case .destinationInvalid(let reason, let since):
      guard let push = access.devices.first(where: { $0.deviceKey == delivery.deviceKey })?.push,
        push.destination?.token == destination.token
      else { return }
      if let since, since < push.receivedAt.date {
        retry(delivery, after: nextDelay(of: delivery), because: reason)
      } else {
        access.updatePush(of: delivery.deviceKey) {
          $0.destination = nil
          $0.failure = .init(reason: reason, at: now)
        }
      }
    case .serverFailed(let reason):
      retry(delivery, after: Self.serverFailureDelay, because: reason)
    case .retry(let reason):
      retry(delivery, after: nextDelay(of: delivery), because: reason)
    }
  }

  private func nextDelay(of delivery: Delivery) -> TimeInterval {
    guard let previous = retries[delivery] else { return Self.firstRetryDelay }
    return min(previous.delay * 2, Self.longestRetryDelay)
  }

  private func retry(_ delivery: Delivery, after delay: TimeInterval, because reason: String) {
    retries[delivery] = Retry(delay: delay, deadline: access.clock.now() + delay)
    access.updatePush(of: delivery.deviceKey) {
      $0.failure = .init(reason: reason, at: RemoteTimestamp(access.date()))
    }
  }

  private func scheduleRetry() {
    let now = access.clock.now()
    guard let deadline = retries.values.map(\.deadline).filter({ $0 > now }).min() else { return }
    cancelRetry = access.clock.schedule(deadline, .main) { [weak self] in
      MainActor.assumeIsolated { self?.setNeedsRefresh() }
    }
  }
}
