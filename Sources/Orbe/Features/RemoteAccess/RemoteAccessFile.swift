import CryptoKit
import Foundation
import OrbeRemoteWire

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
    guard let contents = try? JSONDecoder().decode(Contents.self, from: data) else {
      NSLog("%@", "[remote] cannot read \(url.path)")
      return empty
    }
    guard contents.macId == macId else {
      try? FileManager.default.removeItem(at: url)
      return empty
    }
    return contents
  }

  func write(_ contents: Contents) throws {
    let data = try JSONEncoder().encode(contents)
    let temporary = directory.appendingPathComponent(".\(Self.name).\(UUID().uuidString)")
    let descriptor = open(
      temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
    guard descriptor >= 0 else { throw Self.lastError() }
    do {
      let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: false)
      defer { try? handle.close() }
      try handle.write(contentsOf: data)
      guard rename(temporary.path, url.path) == 0 else { throw Self.lastError() }
    } catch {
      unlink(temporary.path)
      throw error
    }
  }

  private static func lastError() -> POSIXError {
    POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
  }
}
