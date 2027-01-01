import Foundation

public struct RegistrationRequest: Codable, Equatable, Sendable {
  public var name: String
  public var commit: Data

  public init(name: String, commit: Data) {
    self.name = name
    self.commit = commit
  }
}

public struct RegistrationNonce: Codable, Equatable, Sendable {
  public var nonce: Data

  public init(nonce: Data) {
    self.nonce = nonce
  }
}
