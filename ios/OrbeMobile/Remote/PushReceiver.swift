import OSLog
import Observation
import OrbeRemoteWire
import Synchronization
import UIKit
import UserNotifications

final class PushReceiver: NSObject, UIApplicationDelegate {
  private static let log = Logger(subsystem: "dev.orbe.ios", category: "push")

  private var macs: RemoteMacs?
  private var state: AppState?
  private var reconciliation = PushReconciliation()
  private nonisolated let presentations = PushPresentationQueue()

  func start(_ macs: RemoteMacs, opening state: AppState) {
    self.macs = macs
    self.state = state
    UNUserNotificationCenter.current().delegate = self
    Task {
      for await isInUse in Observations({ macs.isInUse }) where isInUse { await requestToken() }
    }
    Task {
      for await (foreground, all) in Observations({ (macs.foreground, macs.all) }) {
        reconciliation.setForeground(foreground)
        reconciliation.update(all)
        removeEnded(from: macs)
      }
    }
  }

  private func requestToken() async {
    do {
      let center = UNUserNotificationCenter.current()
      guard try await center.requestAuthorization(options: [.alert, .sound]) else { return }
      UIApplication.shared.registerForRemoteNotifications()
    } catch {
      Self.log.error("通知の許可を確認できない: \(error.localizedDescription, privacy: .public)")
    }
  }

  private func removeEnded(from macs: RemoteMacs) {
    reconciliation.setForeground(macs.foreground)
    guard macs.isActive, let check = reconciliation.begin(inFlight: presentations.inFlight) else {
      return
    }
    Task {
      let delivered = await Self.delivered(for: check)
      reconciliation.setForeground(macs.foreground)
      let ended = reconciliation.finish(
        check, delivered: delivered, in: macs.all, inFlight: presentations.inFlight)
      if !ended.isEmpty {
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ended)
      }
      removeEnded(from: macs)
    }
  }

  private nonisolated static func delivered(for check: PushReconciliation.Check) async
    -> [String: PushTarget]
  {
    let notifications = await UNUserNotificationCenter.current().deliveredNotifications()
    return notifications.reduce(into: [:]) { targets, notification in
      let request = notification.request
      if let push = PushSubject(request.content),
        check.includes(request.identifier, from: push.macId)
      {
        targets[request.identifier] = PushTarget(push, with: .keychain)
      }
    }
  }

  func application(
    _ application: UIApplication,
    didRegisterForRemoteNotificationsWithDeviceToken token: Data
  ) {
    macs?.receive(pushToken: token.map { String(format: "%02x", $0) }.joined())
  }

  func application(
    _ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: any Error
  ) {
    Self.log.error("通知の宛先を取得できない: \(error.localizedDescription, privacy: .public)")
  }
}

// async 版のメソッドで受け取ると、iOS の完了ハンドラーがメインスレッド外で呼ばれ、アプリが終了する。
extension PushReceiver: UNUserNotificationCenterDelegate {
  nonisolated func userNotificationCenter(
    _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
    withCompletionHandler finish: @escaping @Sendable (UNNotificationPresentationOptions) -> Void
  ) {
    let identifier = notification.request.identifier
    let push = PushSubject(notification.request.content)
    presentations.enqueue(
      identifier,
      prepare: { push.map { PushTarget($0, with: .keychain) } },
      commit: { target in
        let options =
          target.flatMap { self.state?.presentationOptions(for: $0) } ?? [.banner, .list, .sound]
        if !options.isEmpty, let macs = self.macs {
          self.reconciliation.setForeground(macs.foreground)
          self.reconciliation.willPresent(identifier, target: target, in: macs.all)
        }
        finish(options)
      },
      onIdle: {
        if let macs = self.macs { self.removeEnded(from: macs) }
      })
  }

  nonisolated func userNotificationCenter(
    _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
    withCompletionHandler finish: @escaping @Sendable () -> Void
  ) {
    guard let push = PushSubject(response.notification.request.content) else { return finish() }
    Task {
      let target = PushTarget(push, with: .keychain, forOpening: true)
      await MainActor.run {
        state?.open(target)
        finish()
      }
    }
  }
}

final class PushPresentationQueue: Sendable {
  private struct State: Sendable {
    var inFlight: [String: Int] = [:]
    var tail: Task<Void, Never>?
    var nextID: UInt64 = 0
  }

  private let state = Mutex(State())

  var inFlight: Set<String> { state.withLock { Set($0.inFlight.keys) } }

  @discardableResult func enqueue<Value: Sendable>(
    _ identifier: String,
    prepare: @escaping @Sendable () async -> Value,
    commit: @escaping @MainActor @Sendable (Value) -> Void,
    onIdle: @escaping @MainActor @Sendable () -> Void = {}
  ) -> Task<Void, Never> {
    state.withLock { state in
      state.inFlight[identifier, default: 0] += 1
      let previous = state.tail
      state.nextID &+= 1
      let id = state.nextID
      let task = Task {
        let value = await prepare()
        await previous?.value
        await MainActor.run {
          commit(value)
          if self.finish(identifier, taskID: id) == 0 { onIdle() }
        }
      }
      state.tail = task
      return task
    }
  }

  private func finish(_ identifier: String, taskID: UInt64) -> Int {
    state.withLock { state in
      let remaining = (state.inFlight[identifier] ?? 1) - 1
      if remaining <= 0 {
        state.inFlight.removeValue(forKey: identifier)
      } else {
        state.inFlight[identifier] = remaining
      }
      if state.nextID == taskID { state.tail = nil }
      return max(0, remaining)
    }
  }
}

struct PushReconciliation {
  enum Scope: Equatable, Sendable {
    case all
    case macs(Set<Mac.ID>)
    case identifiers(Set<String>)
  }

  struct Check: Sendable {
    fileprivate let generation: Int
    let scope: Scope

    func includes(_ identifier: String, from mac: Mac.ID) -> Bool {
      switch scope {
      case .all: true
      case .macs(let ids): ids.contains(mac)
      case .identifiers(let ids): ids.contains(identifier)
      }
    }
  }

  private enum Presented: Equatable {
    case known(PushTarget)
    case unknown
  }

  private var generation: Int?
  private var previous: [Mac] = []
  private var pendingMacs: Set<Mac.ID>?
  private var awaitingUpdate: [String: PushTarget] = [:]
  private var lastPresented: [String: Presented] = [:]
  private var isChecking = false
  private var collided: Set<String> = []

  mutating func setForeground(_ foreground: (isActive: Bool, generation: Int)) {
    let generation = foreground.isActive ? foreground.generation : nil
    guard self.generation != generation else { return }
    self.generation = generation
    pendingMacs = nil
    isChecking = false
    collided = []
    lastPresented = [:]
  }

  mutating func update(_ macs: [Mac]) {
    for id in Set(previous.map(\.id)).union(macs.map(\.id)) {
      let before = previous[id]
      let after = macs[id]
      guard before != after else { continue }
      pendingMacs?.insert(id)
      awaitingUpdate = awaitingUpdate.filter { _, target in
        guard target.mac == id else { return true }
        guard let after else { return false }
        guard after.link == .connected else { return !target.isOver(in: macs) }
        let keptConnection = before?.link == .connected && before?.snapshotID == after.snapshotID
        return keptConnection && target.awaitsUpdate(in: macs)
      }
    }
    previous = macs
  }

  mutating func begin(inFlight: Set<String> = []) -> Check? {
    guard let generation, !isChecking else { return nil }
    let readyCollided = collided.subtracting(inFlight)
    let scope: Scope
    if readyCollided.isEmpty {
      if let pendingMacs, pendingMacs.isEmpty { return nil }
      scope = pendingMacs.map(Scope.macs) ?? .all
      pendingMacs = []
    } else {
      scope = .identifiers(readyCollided)
      collided.subtract(readyCollided)
    }
    isChecking = true
    return Check(generation: generation, scope: scope)
  }

  mutating func willPresent(_ identifier: String, target: PushTarget?, in macs: [Mac]) {
    update(macs)
    awaitingUpdate[identifier] = target.flatMap { $0.awaitsUpdate(in: macs) ? $0 : nil }
    if generation != nil { lastPresented[identifier] = target.map(Presented.known) ?? .unknown }
  }

  mutating func finish(
    _ check: Check, delivered: [String: PushTarget], in macs: [Mac],
    inFlight: Set<String> = []
  ) -> [String] {
    guard generation == check.generation, isChecking else { return [] }
    isChecking = false
    update(macs)
    var ended: [String] = delivered.compactMap { id, target in
      guard check.includes(id, from: target.mac),
        shouldEnd(id, delivered: target, in: macs, inFlight: inFlight)
      else { return nil }
      return id
    }
    for (id, presented) in lastPresented where delivered[id] == nil {
      guard case .known(let target) = presented, check.includes(id, from: target.mac) else {
        continue
      }
      if shouldEnd(id, delivered: nil, in: macs, inFlight: inFlight) { ended.append(id) }
    }
    return ended
  }

  private mutating func shouldEnd(
    _ id: String, delivered target: PushTarget?, in macs: [Mac], inFlight: Set<String>
  ) -> Bool {
    if inFlight.contains(id) {
      collided.insert(id)
      return false
    }
    let current: PushTarget
    switch lastPresented[id] {
    case .known(let latest):
      current = latest
      if latest == target { lastPresented[id] = nil }
    case .unknown:
      return false
    case nil:
      guard let target else { return false }
      current = target
    }
    guard awaitingUpdate[id] != current else { return false }
    awaitingUpdate[id] = nil
    guard current.isOver(in: macs) else { return false }
    lastPresented[id] = nil
    return true
  }
}
