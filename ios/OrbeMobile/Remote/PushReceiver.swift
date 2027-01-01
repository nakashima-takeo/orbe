import OSLog
import Observation
import OrbeRemoteWire
import UIKit
import UserNotifications

final class PushReceiver: NSObject, UIApplicationDelegate {
  private static let log = Logger(subsystem: "dev.orbe.ios", category: "push")

  private var macs: RemoteMacs?
  private var state: AppState?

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
    let delivered = await Self.delivered()
    let all = macs.all
    let ended = delivered.filter { PushTarget($0.value, with: .keychain).isOver(in: all) }
    UNUserNotificationCenter.current()
      .removeDeliveredNotifications(withIdentifiers: Array(ended.keys))
  }

  private nonisolated static func delivered() async -> [String: PushSubject] {
    let notifications = await UNUserNotificationCenter.current().deliveredNotifications()
    return notifications.reduce(into: [:]) { subjects, notification in
      subjects[notification.request.identifier] = PushSubject(notification.request.content)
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
    _ center: UNUserNotificationCenter, willPresent notification: UNNotification
  ) async -> UNNotificationPresentationOptions {
    let push = PushSubject(notification.request.content)
    return await isResponseShown(push) ? [.list, .sound] : [.banner, .list, .sound]
  }

  // async 版のメソッドで受け取ると、iOS の完了ハンドラーがメインスレッド外で呼ばれ、アプリが終了する。
  nonisolated func userNotificationCenter(
    _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
    withCompletionHandler finish: @escaping () -> Void
  ) {
    if let push = PushSubject(response.notification.request.content) {
      Task { await open(push) }
    }
    finish()
  }

  private func isResponseShown(_ push: PushSubject?) -> Bool {
    guard let state, let push else { return false }
    let target = PushTarget(push, with: .keychain)
    guard case .done = target.event else { return false }
    return state.isShowing(target)
  }

  private func open(_ push: PushSubject) { state?.open(PushTarget(push, with: .keychain)) }
}
