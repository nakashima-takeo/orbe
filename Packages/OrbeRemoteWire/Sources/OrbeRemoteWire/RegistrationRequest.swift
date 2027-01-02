import Foundation

public struct RegistrationRequest: Codable, Equatable, Sendable {
  public var name: String
  public var commit: Data
  // デバイスが端末を使うという申告。真でも、端末の操作は許可されない。
  public var usesTerminals: Bool?

  public init(name: String, commit: Data, usesTerminals: Bool? = nil) {
    self.name = name
    self.commit = commit
    self.usesTerminals = usesTerminals
  }
}

public struct RegistrationReply: Codable, Equatable, Sendable {
  public var nonce: Data
  public var macId: UUID
  public var endpoint: String

  public init(nonce: Data, macId: UUID, endpoint: String) {
    self.nonce = nonce
    self.macId = macId
    self.endpoint = endpoint
  }
}

public struct RegistrationNonce: Codable, Equatable, Sendable {
  public var nonce: Data

  public init(nonce: Data) {
    self.nonce = nonce
  }
}
