import CryptoKit
import Foundation

public struct PushDetails: Codable, Equatable, Sendable {
  public var macName: String
  public var workspace: String
  public var agent: String?
  public var job: Job?
  public var heading: String?
  public var stateChangedAt: RemoteTimestamp?

  public init(
    macName: String, workspace: String, agent: String? = nil, job: Job? = nil,
    heading: String? = nil, stateChangedAt: RemoteTimestamp? = nil
  ) {
    self.macName = macName
    self.workspace = workspace
    self.agent = agent
    self.job = job
    self.heading = heading
    self.stateChangedAt = stateChangedAt
  }

  public struct Job: Codable, Equatable, Sendable {
    public var jobId: String
    public var name: String

    public init(jobId: String, name: String) {
      self.jobId = jobId
      self.name = name
    }
  }
}

public struct SealedPushDetails: Codable, Equatable, Sendable {
  private static let ciphersuite = HPKE.Ciphersuite.P256_SHA256_AES_GCM_256

  public var encapsulatedKey: Data
  public var ciphertext: Data

  public init(_ details: PushDetails, from macId: UUID, to encryptionKey: Data) throws {
    var sender = try HPKE.Sender(
      recipientKey: P256.KeyAgreement.PublicKey(compressedRepresentation: encryptionKey),
      ciphersuite: Self.ciphersuite, info: Self.info(macId))
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    ciphertext = try sender.seal(encoder.encode(details))
    encapsulatedKey = sender.encapsulatedKey
  }

  public func open(
    from macId: UUID, with key: some HPKEDiffieHellmanPrivateKey
  ) throws -> PushDetails {
    var recipient = try HPKE.Recipient(
      privateKey: key, ciphersuite: Self.ciphersuite, info: Self.info(macId),
      encapsulatedKey: encapsulatedKey)
    return try JSONDecoder().decode(PushDetails.self, from: recipient.open(ciphertext))
  }

  private static func info(_ macId: UUID) -> Data {
    Data("orbe-remote-1 push\0".utf8) + macId.bytes
  }
}
