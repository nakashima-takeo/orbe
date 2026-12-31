import Foundation

public struct PushMessage: Codable, Equatable, Sendable {
  public var aps: PushPresentation
  public var orbe: PushSubject

  public init(aps: PushPresentation, orbe: PushSubject) {
    self.aps = aps
    self.orbe = orbe
  }
}

public struct PushPresentation: Codable, Equatable, Sendable {
  public enum InterruptionLevel: String, Codable, Sendable {
    case active
    case timeSensitive = "time-sensitive"
  }

  public struct Alert: Codable, Equatable, Sendable {
    public var body: String

    public init(body: String) {
      self.body = body
    }
  }

  private enum CodingKeys: String, CodingKey {
    case alert, sound
    case interruptionLevel = "interruption-level"
    case mutableContent = "mutable-content"
  }

  public var alert: Alert
  public var sound: String?
  public var interruptionLevel: InterruptionLevel
  public private(set) var mutableContent = 1

  public init(body: String, sound: String?, interruptionLevel: InterruptionLevel) {
    alert = Alert(body: body)
    self.sound = sound
    self.interruptionLevel = interruptionLevel
  }
}

public struct PushSubject: Codable, Equatable, Sendable {
  public enum Kind: String, Sendable {
    case waiting
    case jobWaiting = "job_waiting"
    case done
  }

  public var macId: UUID
  public var kind: String
  public var tabId: Int?
  public var runId: UUID?
  public var requestId: String?
  public var details: SealedPushDetails

  public init(
    macId: UUID, kind: Kind, tabId: Int? = nil, runId: UUID? = nil, requestId: String? = nil,
    details: SealedPushDetails
  ) {
    self.macId = macId
    self.kind = kind.rawValue
    self.tabId = tabId
    self.runId = runId
    self.requestId = requestId
    self.details = details
  }
}
