import Foundation
import OrbeRemoteWire
import UserNotifications

extension PushSubject {
  init?(_ content: UNNotificationContent) {
    guard let orbe = content.userInfo["orbe"], JSONSerialization.isValidJSONObject(orbe),
      let data = try? JSONSerialization.data(withJSONObject: orbe),
      let subject = try? JSONDecoder().decode(Self.self, from: data)
    else { return nil }
    self = subject
  }

  func openDetails(with keys: PushKeys) -> PushDetails? {
    guard let key = try? keys.read(macId) else { return nil }
    return try? details.open(from: macId, with: key)
  }
}

extension UNNotificationContent {
  func opened(with keys: PushKeys) -> UNNotificationContent {
    guard let details = PushSubject(self)?.openDetails(with: keys),
      let content = mutableCopy() as? UNMutableNotificationContent
    else { return self }
    content.title = [details.workspace, details.job?.name].compactMap(\.self)
      .joined(separator: " · ")
    content.subtitle = [details.macName, details.agent].compactMap(\.self)
      .joined(separator: " · ")
    content.body = [body, details.heading].compactMap(\.self).joined(separator: "\n")
    return content
  }
}
