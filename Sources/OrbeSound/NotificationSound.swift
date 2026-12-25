import Foundation

public enum NotificationSound: String, CaseIterable, Sendable {
  case glass, pulse, wood, air, emblem, reply, bounce, arcade, steel, piano, whistle, deep

  public static let `default`: NotificationSound = .emblem
}

public enum AgentSoundEvent: String, CaseIterable, Sendable {
  case done, waiting
}
