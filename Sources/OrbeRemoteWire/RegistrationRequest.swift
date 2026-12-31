import CryptoKit
import Foundation

public struct RegistrationRequest: Codable, Equatable, Sendable {
  public var name: String
  public var deviceKey: Data
  public var macKey: Data
  public var proof: Data

  public init(name: String, deviceKey: Data, macKey: Data, proof: Data) {
    self.name = name
    self.deviceKey = deviceKey
    self.macKey = macKey
    self.proof = proof
  }

  public init(name: String, deviceKey: Data, for info: RegistrationInfo) {
    self.init(name: name, deviceKey: deviceKey, macKey: info.macKey, proof: Data())
    proof = Data(
      HMAC<SHA256>.authenticationCode(
        for: message(macId: info.macId), using: SymmetricKey(data: info.secret)))
  }

  public func isValid(macId: UUID, secret: Data) -> Bool {
    HMAC<SHA256>.isValidAuthenticationCode(
      proof, authenticating: message(macId: macId), using: SymmetricKey(data: secret))
  }

  private func message(macId: UUID) -> Data {
    Data("orbe-remote-1 register\0".utf8) + macId.bytes + macKey + deviceKey + Data(name.utf8)
  }
}
