import Foundation
import OrbeRemoteWire

public struct RegisteredMac: Equatable, Identifiable, Sendable {
  public let id: UUID
  public var name: String
  public var endpoint: RemoteEndpoint
  public let macKey: PeerPublicKey
  public let linkSecret: RegistrationSecret
  public var lastConnectedAt: Date?

  public init(
    id: UUID, name: String, endpoint: RemoteEndpoint, macKey: PeerPublicKey,
    linkSecret: RegistrationSecret, lastConnectedAt: Date? = nil
  ) {
    self.id = id
    self.name = name
    self.endpoint = endpoint
    self.macKey = macKey
    self.linkSecret = linkSecret
    self.lastConnectedAt = lastConnectedAt
  }

  init(_ info: RegistrationInfo, linkSecret: RegistrationSecret) {
    self.init(
      id: info.macId, name: info.macName, endpoint: info.endpoint, macKey: info.macKey,
      linkSecret: linkSecret)
  }
}

extension RegisteredMac: Codable {
  private enum CodingKeys: CodingKey {
    case id
    case name
    case macKey
    case linkSecret
    case lastConnectedAt
  }

  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    self.init(
      id: try container.decode(UUID.self, forKey: .id),
      name: try container.decode(String.self, forKey: .name),
      endpoint: try RemoteEndpoint(from: decoder),
      macKey: try container.decode(PeerPublicKey.self, forKey: .macKey),
      linkSecret: try container.decode(RegistrationSecret.self, forKey: .linkSecret),
      lastConnectedAt: try container.decodeIfPresent(Date.self, forKey: .lastConnectedAt))
  }

  public func encode(to encoder: any Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(id, forKey: .id)
    try container.encode(name, forKey: .name)
    try endpoint.encode(to: encoder)
    try container.encode(macKey, forKey: .macKey)
    try container.encode(linkSecret, forKey: .linkSecret)
    try container.encodeIfPresent(lastConnectedAt, forKey: .lastConnectedAt)
  }
}
