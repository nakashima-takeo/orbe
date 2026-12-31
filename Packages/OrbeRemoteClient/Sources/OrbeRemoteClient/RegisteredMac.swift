import Foundation
import OrbeRemoteWire

public struct RegisteredMac: Codable, Equatable, Identifiable, Sendable {
  public let id: UUID
  public var name: String
  public let host: String
  public let port: UInt16
  public let macKey: Data
  public var lastConnectedAt: Date?

  public init(
    id: UUID, name: String, host: String, port: UInt16, macKey: Data, lastConnectedAt: Date? = nil
  ) {
    self.id = id
    self.name = name
    self.host = host
    self.port = port
    self.macKey = macKey
    self.lastConnectedAt = lastConnectedAt
  }

  init(_ info: RegistrationInfo) {
    self.init(
      id: info.macId, name: info.macName, host: info.host, port: info.port, macKey: info.macKey)
  }
}

public struct DeviceKey: Sendable {
  public let publicKey: Data
  public let sign: @Sendable (Data) throws -> Data

  public init(publicKey: Data, sign: @escaping @Sendable (Data) throws -> Data) {
    self.publicKey = publicKey
    self.sign = sign
  }
}
