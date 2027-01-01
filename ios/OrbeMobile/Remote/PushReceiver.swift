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
      for await _ in Observations({ macs.all }) { await removeEnded(from: macs) }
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

  private func removeEnded(from macs: RemoteMacs) async {
    while true {
      reconciliation.begin()
      let delivered = await Self.delivered()
      let result = reconciliation.finish(delivered, in: macs.all)
      if !result.remove.isEmpty {
        UNUserNotificationCenter.current().removeDeliveredNotifications(
          withIdentifiers: result.remove)
      }
      if !result.recheck { return }
    }
  }

  private nonisolated static func delivered() async -> [String: PushTarget] {
    let notifications = await UNUserNotificationCenter.current().deliveredNotifications()
    return notifications.reduce(into: [:]) { targets, notification in
      let request = notification.request
      if let push = PushSubject(request.content) {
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
        if !options.isEmpty { reconciliation.willPresent(identifier) }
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
  private var presented: Set<String>?

  mutating func begin() { presented = [] }

  mutating func willPresent(_ identifier: String) { presented?.insert(identifier) }

  mutating func finish(_ delivered: [String: PushTarget], in macs: [Mac]) -> (
    remove: [String], recheck: Bool
  ) {
    let presented = self.presented ?? []
    self.presented = nil
    let ended = delivered.compactMap { id, target in
      !presented.contains(id) && target.isOver(in: macs) ? id : nil
    }
    return (ended, !presented.isEmpty)
  }
}
