import CryptoKit
import Foundation
import OrbeRemoteWire
import Testing

private struct PublicKeyVectors: Decodable {
  struct Valid: Decodable {
    let id: Int
    let publicKey: String
    let privateKey: String
    let sharedSecret: String
  }

  struct Refused: Decodable {
    let publicKey: String
  }

  let valid: [Valid]
  let invalid: [Refused]
  let others: [Refused]
}

struct PeerPublicKeyTests {
  private final class Marker {}

  private let vectors: PublicKeyVectors

  init() throws {
    let file = try #require(
      Bundle(for: Marker.self).url(forResource: "p256-public-keys", withExtension: "json"))
    vectors = try JSONDecoder().decode(PublicKeyVectors.self, from: Data(contentsOf: file))
  }

  private func bytes(_ hex: String) throws -> Data {
    let digits = Array(hex)
    return try Data(
      stride(from: 0, to: digits.count, by: 2).map { index in
        try #require(UInt8(String(digits[index..<min(index + 2, digits.count)]), radix: 16))
      })
  }

  @Test("公開されている有効な点は、すべて受け付け、計算の結果も一致する") func acceptsEveryValidPoint() throws {
    #expect(vectors.valid.count == 330)
    for vector in vectors.valid {
      let sent = try bytes(vector.publicKey)
      let received = try #require(PeerPublicKey(x963Representation: sent), "\(vector.id)")
      #expect(received.x963Representation == sent, "\(vector.id)")
      let key = try P256.KeyAgreement.PublicKey(
        compressedRepresentation: received.compressedRepresentation)
      let secret = try P256.KeyAgreement.PrivateKey(rawRepresentation: bytes(vector.privateKey))
        .sharedSecretFromKeyAgreement(with: key)
      #expect(
        try secret.withUnsafeBytes { Data($0) } == bytes(vector.sharedSecret), "\(vector.id)")
    }
  }

  @Test("無効な点は、どちらの形でも読まない") func refusesEveryInvalidPoint() throws {
    let refused = vectors.invalid + vectors.others
    #expect(vectors.invalid.count == 24)
    #expect(vectors.others.count == 29)
    for key in refused {
      let sent = try bytes(key.publicKey)
      #expect(PeerPublicKey(x963Representation: sent) == nil, "\(key.publicKey)")
      #expect(PeerPublicKey(compressedRepresentation: sent) == nil, "\(key.publicKey)")
    }
  }
}
