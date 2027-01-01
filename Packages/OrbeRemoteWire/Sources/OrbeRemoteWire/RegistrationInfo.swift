import Foundation

public struct RegistrationInfo: Equatable, Sendable {
  public enum Failure: Error, Equatable {
    case notRegistrationInfo
    case newerFormat(Int)
  }

  private struct Fields: Codable {
    var macId: UUID
    var macName: String
    var host: String
    var port: UInt16
    var macKey: PeerPublicKey
    var secret: Data
    var expiresAt: RemoteTimestamp
  }

  private static let scheme = "orbe-register"
  private static let format = 1

  public var macId: UUID
  public var macName: String
  public var host: String
  public var port: UInt16
  public var macKey: PeerPublicKey
  public var secret: RegistrationSecret
  public var expiresAt: RemoteTimestamp

  public init(
    macId: UUID, macName: String, host: String, port: UInt16, macKey: PeerPublicKey,
    secret: RegistrationSecret, expiresAt: RemoteTimestamp
  ) {
    self.macId = macId
    self.macName = macName
    self.host = host
    self.port = port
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
    guard format <= Self.format else { throw .newerFormat(format) }
    guard format == Self.format, let json = Data(base64URL: String(parts[2])),
      let fields = try? JSONDecoder().decode(Fields.self, from: json),
      let secret = RegistrationSecret(fields.secret, for: .registration)
    else { throw .notRegistrationInfo }
    self.init(
      macId: fields.macId, macName: fields.macName, host: fields.host, port: fields.port,
      macKey: fields.macKey, secret: secret, expiresAt: fields.expiresAt)
  }

  public func text() throws -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    let fields = Fields(
      macId: macId, macName: macName, host: host, port: port, macKey: macKey,
      secret: secret.bytes, expiresAt: expiresAt)
    return "\(Self.scheme):\(Self.format):" + (try encoder.encode(fields)).base64URL
  }
}
