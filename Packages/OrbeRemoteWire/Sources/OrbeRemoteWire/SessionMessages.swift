import Foundation

public struct HelloReply: Codable, Equatable, Sendable {
  public var macId: UUID
  public var macName: String
  public var endpoint: String
  public var orbeVersion: String
  public var verbs: [String]
  public var now: RemoteTimestamp

  public init(
    macId: UUID, macName: String, endpoint: String, orbeVersion: String, verbs: [String],
    now: RemoteTimestamp
  ) {
    self.macId = macId
    self.macName = macName
    self.endpoint = endpoint
    self.orbeVersion = orbeVersion
    self.verbs = verbs
    self.now = now
  }
}

public enum RemoteErrorCode: Int, Sendable {
  case registrationExpired = -32012
  case registrationUsed = -32013
  case registrationDeclined = -32014
}

public struct ConnectionClosing: Codable, Equatable, Sendable {
  public static let method = "connection_closing"

  public enum Reason: String, Codable, Sendable {
    case sleep
    case quit
    case accessOff = "access_off"
    case unknown

    public init(from decoder: any Decoder) throws {
      let name = try decoder.singleValueContainer().decode(String.self)
      self = Self(rawValue: name) ?? .unknown
    }
  }

  public var reason: Reason

  public init(reason: Reason) { self.reason = reason }
}
