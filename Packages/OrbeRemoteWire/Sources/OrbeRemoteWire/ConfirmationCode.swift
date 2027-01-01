import CryptoKit
import Foundation

public struct ConfirmationCode: Equatable, Sendable {
  private static let digitCount = 6

  public let digits: String

  public init?(handshakeHash: Data, deviceNonce: Data, macNonce: Data) {
    let inputs = [handshakeHash, deviceNonce, macNonce]
    guard inputs.allSatisfy({ $0.count == 32 }) else { return nil }
    let number = HKDF<SHA256>.deriveKey(
      inputKeyMaterial: SymmetricKey(data: inputs.reduce(Data(), +)),
      info: Data("orbe-remote-1 code".utf8), outputByteCount: 8
    ).withUnsafeBytes { $0.reduce(0) { $0 << 8 | UInt64($1) } }
    let text = String(number % 1_000_000)
    digits = String(repeating: "0", count: Self.digitCount - text.count) + text
  }
}
