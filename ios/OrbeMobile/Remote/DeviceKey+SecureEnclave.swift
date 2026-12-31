import CryptoKit
import Foundation
import OrbeRemoteClient

extension DeviceKey {
  static func makeInSecureEnclave() throws -> Data {
    try SecureEnclave.P256.Signing.PrivateKey().dataRepresentation
  }

  init(inSecureEnclave data: Data) throws {
    let key = try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: data)
    self.init(publicKey: key.publicKey.compressedRepresentation) {
      try key.signature(for: $0).rawRepresentation
    }
  }
}
