import Foundation

public struct HelloRequest: Codable, Equatable, Sendable {
  public var deviceKey: Data
  public var deviceNonce: Data

  public init(deviceKey: Data, deviceNonce: Data) {
    self.deviceKey = deviceKey
    self.deviceNonce = deviceNonce
  }
}

public struct HelloReply: Codable, Equatable, Sendable {
  public var macNonce: Data
  public var signature: Data

  public init(macNonce: Data, signature: Data) {
    self.macNonce = macNonce
    self.signature = signature
  }
}

public struct AuthenticateRequest: Codable, Equatable, Sendable {
  public var signature: Data

  public init(signature: Data) {
    self.signature = signature
  }
}

public struct AuthenticateReply: Codable, Equatable, Sendable {
  public var macId: UUID
  public var macName: String
  public var orbeVersion: String
  public var verbs: [String]
  public var now: RemoteTimestamp

  public init(
    macId: UUID, macName: String, orbeVersion: String, verbs: [String], now: RemoteTimestamp
  ) {
    self.macId = macId
    self.macName = macName
    self.orbeVersion = orbeVersion
    self.verbs = verbs
    self.now = now
  }
}

public enum RemoteErrorCode: Int, Sendable {
  case notAuthenticated = -32010
  case notRegistered = -32011
  case registrationExpired = -32012
  case registrationUsed = -32013
}
