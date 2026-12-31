import Foundation

public struct RegistrationInfo: Codable, Equatable, Sendable {
  public enum Failure: Error, Equatable {
    case notRegistrationInfo
    case newerFormat(Int)
  }

  private static let scheme = "orbe-register"
  private static let format = 1

  public var macId: UUID
  public var macName: String
  public var host: String
  public var port: UInt16
  public var macKey: Data
  public var secret: Data
  public var expiresAt: RemoteTimestamp

  public init(
    macId: UUID, macName: String, host: String, port: UInt16, macKey: Data, secret: Data,
    expiresAt: RemoteTimestamp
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
      let info = try? JSONDecoder().decode(Self.self, from: json)
    else { throw .notRegistrationInfo }
    self = info
  }

  public func text() throws -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    return "\(Self.scheme):\(Self.format):" + (try encoder.encode(self)).base64URL
  }
}
