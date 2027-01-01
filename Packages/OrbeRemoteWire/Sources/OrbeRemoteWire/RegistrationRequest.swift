import Foundation

public struct RegistrationRequest: Codable, Equatable, Sendable {
  public var name: String
  public var commit: Data

  public init(name: String, commit: Data) {
    self.name = name
    self.commit = commit
  }
}

public struct RegistrationReply: Codable, Equatable, Sendable {
  public var nonce: Data
  public var endpoint: String

  public init(nonce: Data, endpoint: String) {
    self.nonce = nonce
    self.endpoint = endpoint
  }
}

public struct RegistrationNonce: Codable, Equatable, Sendable {
  public var nonce: Data

  public init(nonce: Data) {
    self.nonce = nonce
  }
}
