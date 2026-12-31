import CryptoKit
import Foundation
import OrbeRemoteWire
import os

struct MacSigningKey: Codable {
  let privateKey: P256.Signing.PrivateKey

  init() { privateKey = P256.Signing.PrivateKey() }

  init(from decoder: any Decoder) throws {
    privateKey = try P256.Signing.PrivateKey(
      rawRepresentation: decoder.singleValueContainer().decode(Data.self))
  }

  func encode(to encoder: any Encoder) throws {
    var container = encoder.singleValueContainer()
    try container.encode(privateKey.rawRepresentation)
  }

  var publicKey: Data { privateKey.publicKey.compressedRepresentation }
}

struct RegisteredDevice: Codable {
  var name: String
  let deviceKey: Data
  var macKey: MacSigningKey
  var registeredAt: RemoteTimestamp
  var lastConnectedAt: RemoteTimestamp?
  var push: PushRegistration?
}

struct RemoteAccessFile {
  static let name = "remote-access.json"

  struct Contents: Codable {
    var macId: UUID
    var isEnabled = false
    var port: UInt16?
    var devices: [RegisteredDevice] = []
  }

  let directory: URL

  private var url: URL { directory.appendingPathComponent(Self.name) }

  func read(macId: UUID) -> Contents {
    let empty = Contents(macId: macId)
    guard let data = try? Data(contentsOf: url) else { return empty }
    let contents: Contents
    do {
      contents = try JSONDecoder().decode(Contents.self, from: data)
    } catch {
      Log.remote.error(
        """
        cannot read \(Self.name, privacy: .public) (\(url.path, privacy: .private)): \
        \(Log.errorSummary(error), privacy: .public) \
        (\(String(describing: error), privacy: .private))
        """)
      return empty
    }
    guard contents.macId == macId else {
      try? FileManager.default.removeItem(at: url)
      return empty
    }
    return contents
  }

  func write(_ contents: Contents) throws {
    try PrivateFile.write(JSONEncoder().encode(contents), to: url)
  }
}
