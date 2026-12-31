import CryptoKit
import Foundation

public struct SessionChallenge: Equatable, Sendable {
  public enum Side: String, Sendable {
    case mac
    case device
  }

  public var macId: UUID
  public var macKey: Data
  public var hostAddress: Data
  public var deviceKey: Data
  public var deviceNonce: Data
  public var macNonce: Data

  public init(
    macId: UUID, macKey: Data, hostAddress: Data, deviceKey: Data, deviceNonce: Data,
    macNonce: Data
  ) {
    self.macId = macId
    self.macKey = macKey
    self.hostAddress = hostAddress
    self.deviceKey = deviceKey
    self.deviceNonce = deviceNonce
    self.macNonce = macNonce
  }

  public func message(signedBy side: Side) -> Data {
    let parties = macId.bytes + macKey + hostAddress + deviceKey
    return Data("orbe-remote-1 session \(side.rawValue)\0".utf8) + parties + deviceNonce + macNonce
  }

  public func isValid(_ signature: Data, by side: Side) -> Bool {
    let signer =
      switch side {
      case .mac: macKey
      case .device: deviceKey
      }
    guard let key = try? P256.Signing.PublicKey(compressedRepresentation: signer),
      let signature = try? P256.Signing.ECDSASignature(rawRepresentation: signature)
    else { return false }
    return key.isValidSignature(signature, for: message(signedBy: side))
  }
}
