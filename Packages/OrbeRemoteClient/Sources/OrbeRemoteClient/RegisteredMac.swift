import Foundation
import OrbeRemoteWire

public struct RegisteredMac: Codable, Equatable, Identifiable, Sendable {
  public let id: UUID
  public var name: String
  public let host: String
  public let port: UInt16
  public let macKey: PeerPublicKey
  public let linkSecret: RegistrationSecret
  public var lastConnectedAt: Date?

  public init(
    id: UUID, name: String, host: String, port: UInt16, macKey: PeerPublicKey,
    linkSecret: RegistrationSecret, lastConnectedAt: Date? = nil
  ) {
    self.id = id
    self.name = name
    self.host = host
    self.port = port
    self.macKey = macKey
    self.linkSecret = linkSecret
    self.lastConnectedAt = lastConnectedAt
  }

  init(_ info: RegistrationInfo, linkSecret: RegistrationSecret) {
    self.init(
      id: info.macId, name: info.macName, host: info.host, port: info.port, macKey: info.macKey,
      linkSecret: linkSecret)
  }
}
