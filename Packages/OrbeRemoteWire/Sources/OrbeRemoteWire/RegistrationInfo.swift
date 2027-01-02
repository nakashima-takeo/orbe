import Foundation

public struct RegistrationInfo: Equatable, Sendable {
  public enum Failure: Error, Equatable {
    case notRegistrationInfo
    case newerFormat(Int)
  }

  private static let scheme = "orbe-register"
  private static let formats = 1...2

  public var macId: UUID
  public var macName: String
  public var endpoint: RemoteEndpoint
  public var macKey: PeerPublicKey
  public var secret: RegistrationSecret
  public var expiresAt: RemoteTimestamp

  public init(
    macId: UUID, macName: String, endpoint: RemoteEndpoint, macKey: PeerPublicKey,
    secret: RegistrationSecret, expiresAt: RemoteTimestamp
  ) {
    self.macId = macId
    self.macName = macName
    self.endpoint = endpoint
    self.macKey = macKey
    self.secret = secret
    self.expiresAt = expiresAt
  }

  public init(text: String) throws(Failure) {
    let parts = text.trimmingCharacters(in: .whitespacesAndNewlines)
      .split(separator: ":", omittingEmptySubsequences: false)
    guard parts.count == 3, parts[0] == Self.scheme, let format = Int(parts[1]) else {
      throw .notRegistrationInfo
    }
    guard format <= Self.formats.upperBound else { throw .newerFormat(format) }
    guard let json = Data(base64URL: String(parts[2])),
      let fields = try? JSONDecoder().decode(RegistrationFields.self, from: json),
      format == Self.format(for: fields.endpoint),
      let secret = RegistrationSecret(fields.secret, for: .registration)
    else { throw .notRegistrationInfo }
    self.init(
      macId: fields.macId, macName: fields.macName, endpoint: fields.endpoint,
      macKey: fields.macKey, secret: secret, expiresAt: fields.expiresAt)
  }

  public func text() throws -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    let fields = try encoder.encode(RegistrationFields(self)).base64URL
    return "\(Self.scheme):\(Self.format(for: endpoint)):\(fields)"
  }

  // 中継の宛先を読めないアプリが、更新を案内できるように分ける。
  private static func format(for endpoint: RemoteEndpoint) -> Int {
    switch endpoint {
    case .tailscale: formats.lowerBound
    case .relay: formats.upperBound
    }
  }
}

private struct RegistrationFields: Codable {
  private enum CodingKeys: CodingKey {
    case macId
    case macName
    case macKey
    case secret
    case expiresAt
  }

  let macId: UUID
  let macName: String
  let endpoint: RemoteEndpoint
  let macKey: PeerPublicKey
  let secret: Data
  let expiresAt: RemoteTimestamp

  init(_ info: RegistrationInfo) {
    macId = info.macId
    macName = info.macName
    endpoint = info.endpoint
    macKey = info.macKey
    secret = info.secret.bytes
    expiresAt = info.expiresAt
  }

  init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    macId = try container.decode(UUID.self, forKey: .macId)
    macName = try container.decode(String.self, forKey: .macName)
    endpoint = try RemoteEndpoint(from: decoder)
    macKey = try container.decode(PeerPublicKey.self, forKey: .macKey)
    secret = try container.decode(Data.self, forKey: .secret)
    expiresAt = try container.decode(RemoteTimestamp.self, forKey: .expiresAt)
  }

  func encode(to encoder: any Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(macId, forKey: .macId)
    try container.encode(macName, forKey: .macName)
    try endpoint.encode(to: encoder)
    try container.encode(macKey, forKey: .macKey)
    try container.encode(secret, forKey: .secret)
    try container.encode(expiresAt, forKey: .expiresAt)
  }
}
