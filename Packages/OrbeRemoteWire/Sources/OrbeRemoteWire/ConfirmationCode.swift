import CryptoKit
import Foundation

public struct ConfirmationCode: Equatable, Sendable {
  private static let digitCount = 6

  public let digits: String

  init?(handshakeHash: Data, deviceNonce: Data, macNonce: Data) {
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

public struct DeviceConfirmation: Sendable {
  private let handshakeHash: Data
  private let nonce = Data.remoteNonce()

  public init?(_ session: SecureSession) {
    guard session.linkSecret != nil else { return nil }
    handshakeHash = session.handshakeHash
  }

  public var commit: Data { Data(SHA256.hash(data: nonce)) }

  // 相手の乱数を受け取った後でなければ、明かさない。明かした回数を先に記録しないと、番号を試す回数を数え漏らす。
  public consuming func reveal<Failure: Error>(
    after macNonce: Data, recording record: () throws(Failure) -> Void
  ) throws(Failure) -> (nonce: Data, code: ConfirmationCode)? {
    guard
      let code = ConfirmationCode(
        handshakeHash: handshakeHash, deviceNonce: nonce, macNonce: macNonce)
    else { return nil }
    try record()
    return (nonce, code)
  }
}

public struct MacConfirmation: Sendable {
  public let nonce = Data.remoteNonce()
  private let handshakeHash: Data
  private let commit: Data

  public init?(_ session: SecureSession, commit: Data) {
    guard session.linkSecret != nil, commit.count == SHA256.byteCount else { return nil }
    handshakeHash = session.handshakeHash
    self.commit = commit
  }

  public func code(revealing deviceNonce: Data) -> ConfirmationCode? {
    guard Data(SHA256.hash(data: deviceNonce)) == commit else { return nil }
    return ConfirmationCode(
      handshakeHash: handshakeHash, deviceNonce: deviceNonce, macNonce: nonce)
  }
}

extension ConfirmationCode: SecretHolding {}
extension DeviceConfirmation: SecretHolding {}
extension MacConfirmation: SecretHolding {}
