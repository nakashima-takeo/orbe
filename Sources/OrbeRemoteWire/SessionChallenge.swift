import CryptoKit
import Foundation

public struct SessionChallenge: Equatable, Sendable {
  public enum Side: String, Sendable {
    case mac
    case device
  }

  public var macId: UUID
  public var deviceKey: Data
  public var deviceNonce: Data
  public var macNonce: Data

  public init(macId: UUID, deviceKey: Data, deviceNonce: Data, macNonce: Data) {
    self.macId = macId
    self.deviceKey = deviceKey
    self.deviceNonce = deviceNonce
    self.macNonce = macNonce
  }

  public func message(signedBy side: Side) -> Data {
    Data("orbe-remote-1 session \(side.rawValue)\0".utf8) + macId.bytes + deviceKey + deviceNonce
      + macNonce
  }

  public func isValid(_ signature: Data, by side: Side, key: Data) -> Bool {
    guard let key = try? P256.Signing.PublicKey(compressedRepresentation: key),
      let signature = try? P256.Signing.ECDSASignature(rawRepresentation: signature)
    else { return false }
    return key.isValidSignature(signature, for: message(signedBy: side))
  }
}
