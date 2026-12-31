import CryptoKit
import Foundation
import OrbeRemoteWire
import os

struct PushKey: Codable, Equatable {
  enum ImportFailure: Error, Equatable {
    case unknownId
    case unreadable
  }

  private struct Header: Encodable {
    let alg = "ES256"
    let kid: String
  }

  private struct Claims: Encodable {
    let iss: String
    let iat: Int
  }

  private static let fileNamePrefix = "AuthKey_"
  private static let idLength = 10

  let id: String
  private let privateKey: Data

  init(contentsOf url: URL) throws(ImportFailure) {
    let name = url.lastPathComponent
    guard name.hasPrefix(Self.fileNamePrefix) else { throw .unknownId }
    let id = name.dropFirst(Self.fileNamePrefix.count).prefix(Self.idLength)
    let isId = id.allSatisfy { $0.isASCII && ($0.isUppercase || $0.isNumber) }
    guard id.count == Self.idLength, isId else { throw .unknownId }
    guard let pem = try? String(contentsOf: url, encoding: .utf8),
      let key = try? P256.Signing.PrivateKey(pemRepresentation: pem)
    else { throw .unreadable }
    self.id = String(id)
    privateKey = key.rawRepresentation
  }

  func token(teamId: String, issuedAt: Date) throws -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    let claims = Claims(iss: teamId, iat: Int(issuedAt.timeIntervalSince1970))
    let unsigned = [try encoder.encode(Header(kid: id)), try encoder.encode(claims)]
      .map(\.base64URL).joined(separator: ".")
    let signature = try P256.Signing.PrivateKey(rawRepresentation: privateKey)
      .signature(for: Data(unsigned.utf8))
    return unsigned + "." + signature.rawRepresentation.base64URL
  }
}

@MainActor
final class PushKeyStore {
  static let fileName = "push-key.json"

  private let url: URL
  private(set) var key: PushKey?
  var onChange: () -> Void = {}

  init(directory: URL) {
    url = directory.appendingPathComponent(Self.fileName)
    guard let data = try? Data(contentsOf: url) else { return }
    do {
      key = try JSONDecoder().decode(PushKey.self, from: data)
    } catch {
      Log.push.error(
        """
        cannot read \(Self.fileName, privacy: .public) (\(self.url.path, privacy: .private)): \
        \(Log.errorSummary(error), privacy: .public) \
        (\(String(describing: error), privacy: .private))
        """)
    }
  }

  static func forThisMac() -> PushKeyStore? {
    StateDir.base().map { PushKeyStore(directory: $0) }
  }

  func importKey(from file: URL) throws {
    let imported = try PushKey(contentsOf: file)
    try PrivateFile.write(JSONEncoder().encode(imported), to: url)
    key = imported
    onChange()
  }

  func delete() throws {
    do {
      try FileManager.default.removeItem(at: url)
    } catch CocoaError.fileNoSuchFile {}
    key = nil
    onChange()
  }
}
