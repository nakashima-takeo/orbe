import CryptoKit
import Foundation

struct NoiseCipherState: ~Copyable {
  static let tagLength = 16
  static let volumeLimit = 64 << 30
  private static let smallestVolume = 32

  private let key: SymmetricKey
  private var remainingVolume: Int
  private var nonce: UInt64 = 0

  init(key: SymmetricKey, volumeLimit: Int = Self.volumeLimit) {
    self.key = key
    remainingVolume = volumeLimit
  }

  mutating func encrypt(
    _ plaintext: Data, authenticating data: Data
  ) throws(SecureChannelFailure) -> Data {
    let remaining = try remainingVolume(after: plaintext.count + Self.tagLength)
    let number = nonce
    nonce += 1
    remainingVolume = remaining
    do {
      let box = try AES.GCM.seal(
        plaintext, using: key, nonce: Self.nonce(number), authenticating: data)
      return box.ciphertext + box.tag
    } catch {
      throw .ownKeyUnusable
    }
  }

  mutating func decrypt(
    _ ciphertext: Data, authenticating data: Data
  ) throws(SecureChannelFailure) -> Data {
    let remaining = try remainingVolume(after: ciphertext.count)
    guard ciphertext.count >= Self.tagLength else { throw .rejected }
    do {
      let box = try AES.GCM.SealedBox(
        nonce: Self.nonce(nonce), ciphertext: ciphertext.dropLast(Self.tagLength),
        tag: ciphertext.suffix(Self.tagLength))
      let plaintext = try AES.GCM.open(box, using: key, authenticating: data)
      nonce += 1
      remainingVolume = remaining
      return plaintext
    } catch {
      throw .rejected
    }
  }

  private func remainingVolume(after length: Int) throws(SecureChannelFailure) -> Int {
    let remaining = remainingVolume - max(length, Self.smallestVolume)
    guard remaining >= 0 else { throw .recordLimitReached }
    return remaining
  }

  private static func nonce(_ number: UInt64) throws -> AES.GCM.Nonce {
    try AES.GCM.Nonce(data: Data(count: 4) + withUnsafeBytes(of: number.bigEndian) { Data($0) })
  }
}

struct NoiseSymmetricState: ~Copyable {
  private static let keyLength = 32

  private(set) var hash: Data
  private var chainingKey: SymmetricKey
  private var cipher: NoiseCipherState?

  init(protocolName: String, prologue: Data) {
    let name = Data(protocolName.utf8)
    hash = name + Data(count: SHA256.byteCount - name.count)
    chainingKey = SymmetricKey(data: hash)
    mixHash(prologue)
  }

  mutating func mixHash(_ data: Data) {
    hash = Data(SHA256.hash(data: hash + data))
  }

  mutating func mixKey(_ input: some ContiguousBytes) {
    let keys = derive(2, from: input)
    chainingKey = keys[0]
    cipher = NoiseCipherState(key: keys[1])
  }

  mutating func mixKeyAndHash(_ input: some ContiguousBytes) {
    let keys = derive(3, from: input)
    chainingKey = keys[0]
    mixHash(keys[1].withUnsafeBytes { Data($0) })
    cipher = NoiseCipherState(key: keys[2])
  }

  mutating func encryptAndHash(_ plaintext: Data) throws(SecureChannelFailure) -> Data {
    guard let ciphertext = try cipher?.encrypt(plaintext, authenticating: hash) else {
      throw .ownKeyUnusable
    }
    mixHash(ciphertext)
    return ciphertext
  }

  mutating func decryptAndHash(_ ciphertext: Data) throws(SecureChannelFailure) -> Data {
    guard let plaintext = try cipher?.decrypt(ciphertext, authenticating: hash) else {
      throw .ownKeyUnusable
    }
    mixHash(ciphertext)
    return plaintext
  }

  consuming func split() -> NoiseKeys {
    let keys = derive(3, from: Data())
    return NoiseKeys(
      initiator: NoiseCipherState(key: keys[0]), responder: NoiseCipherState(key: keys[1]),
      additional: keys[2], handshakeHash: hash)
  }

  private func derive(_ count: Int, from input: some ContiguousBytes) -> [SymmetricKey] {
    let length = Self.keyLength
    let output = chainingKey.withUnsafeBytes { salt in
      HKDF<SHA256>.deriveKey(
        inputKeyMaterial: SymmetricKey(data: input), salt: salt, info: Data(),
        outputByteCount: count * length)
    }
    return output.withUnsafeBytes { bytes in
      (0..<count).map { index in
        SymmetricKey(
          data: UnsafeRawBufferPointer(rebasing: bytes[index * length..<(index + 1) * length]))
      }
    }
  }
}

struct NoiseKeys: ~Copyable {
  var initiator: NoiseCipherState
  var responder: NoiseCipherState
  let additional: SymmetricKey
  let handshakeHash: Data
}
