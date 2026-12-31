import Foundation

public enum RemoteApp {
  public static let bundleId = "dev.orbe.ios"
  public static let teamId: String? = nil
}

public struct PushDestination: Codable, Equatable, Sendable {
  public enum Environment: String, Codable, Sendable {
    case development
    case production
  }

  public var token: String
  public var environment: Environment
  public var encryptionKey: Data

  public init(token: String, environment: Environment, encryptionKey: Data) {
    self.token = token
    self.environment = environment
    self.encryptionKey = encryptionKey
  }
}
