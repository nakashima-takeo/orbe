import UserNotifications

final class NotificationService: UNNotificationServiceExtension {
  override func didReceive(
    _ request: UNNotificationRequest,
    withContentHandler deliver: @escaping (UNNotificationContent) -> Void
  ) {
    deliver(request.content.opened(with: .keychain))
  }
}
