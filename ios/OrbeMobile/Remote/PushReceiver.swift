import OSLog
import Observation
import OrbeRemoteWire
import UIKit
import UserNotifications

final class PushReceiver: NSObject, UIApplicationDelegate {
  private static let log = Logger(subsystem: "dev.orbe.ios", category: "push")

  private var macs: RemoteMacs?
  private var state: AppState?
  private var reconciliation = PushReconciliation()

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
    guard macs.isActive, let check = reconciliation.begin() else { return }
    Task {
      let delivered = await Self.delivered(for: check)
      reconciliation.setForeground(macs.foreground)
      let ended = reconciliation.finish(check, delivered: delivered, in: macs.all)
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

extension PushReceiver: UNUserNotificationCenterDelegate {
  nonisolated func userNotificationCenter(
    _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
    withCompletionHandler finish: @escaping @Sendable (UNNotificationPresentationOptions) -> Void
  ) {
    let identifier = notification.request.identifier
    let push = PushSubject(notification.request.content)
    Task {
      let target = push.map { PushTarget($0, with: .keychain) }
      await MainActor.run {
        let options =
          target.flatMap { state?.presentationOptions(for: $0) } ?? [.banner, .list, .sound]
        if !options.isEmpty, let macs {
          reconciliation.setForeground(macs.foreground)
          reconciliation.willPresent(identifier, target: target, in: macs.all)
        }
        finish(options)
      }
    }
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

  private var generation: Int?
  private var previous: [Mac] = []
  private var pendingMacs: Set<Mac.ID>?
  private var awaitingUpdate: [String: PushTarget] = [:]
  private var presented: Set<String>?
  private var collided: Set<String> = []

  mutating func setForeground(_ foreground: (isActive: Bool, generation: Int)) {
    let generation = foreground.isActive ? foreground.generation : nil
    guard self.generation != generation else { return }
    self.generation = generation
    pendingMacs = nil
    presented = nil
    collided = []
  }

  mutating func update(_ macs: [Mac]) {
    for id in Set(previous.map(\.id)).union(macs.map(\.id)) {
      let before = previous[id]
      let after = macs[id]
      guard
        before?.contents != after?.contents || before?.link != after?.link
          || before?.snapshotGeneration != after?.snapshotGeneration
          || before?.answeredRequests != after?.answeredRequests
      else { continue }
      pendingMacs?.insert(id)
      awaitingUpdate = awaitingUpdate.filter { _, target in
        guard target.mac == id else { return true }
        guard let after else { return false }
        guard after.link == .connected else { return true }
        let keptConnection =
          before?.link == .connected && before?.snapshotGeneration == after.snapshotGeneration
        return keptConnection && target.awaitsUpdate(in: macs)
      }
    }
    previous = macs
  }

  mutating func begin() -> Check? {
    guard let generation, presented == nil else { return nil }
    let scope: Scope
    if collided.isEmpty {
      if let pendingMacs, pendingMacs.isEmpty { return nil }
      scope = pendingMacs.map(Scope.macs) ?? .all
      pendingMacs = []
    } else {
      scope = .identifiers(collided)
      collided = []
    }
    presented = []
    return Check(generation: generation, scope: scope)
  }

  mutating func willPresent(_ identifier: String, target: PushTarget?, in macs: [Mac]) {
    update(macs)
    presented?.insert(identifier)
    awaitingUpdate[identifier] = target.flatMap { $0.awaitsUpdate(in: macs) ? $0 : nil }
  }

  mutating func finish(_ check: Check, delivered: [String: PushTarget], in macs: [Mac]) -> [String]
  {
    guard generation == check.generation, let presented else { return [] }
    self.presented = nil
    update(macs)
    var ended: [String] = []
    for (id, target) in delivered where check.includes(id, from: target.mac) {
      if presented.contains(id) {
        collided.insert(id)
      } else if awaitingUpdate[id] != target {
        awaitingUpdate[id] = nil
        if target.isOver(in: macs) { ended.append(id) }
      }
    }
    return ended
  }
}
