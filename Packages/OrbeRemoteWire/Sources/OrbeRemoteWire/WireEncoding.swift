import CryptoKit
import Foundation

extension Data {
  public static let remoteNonceLength = 32

  public static func remoteNonce() -> Data {
    SymmetricKey(size: SymmetricKeySize(bitCount: remoteNonceLength * 8))
      .withUnsafeBytes { Data($0) }
  }

  public var base64URL: String {
    String(
      base64EncodedString().compactMap { (character: Character) -> Character? in
        switch character {
        case "+": "-"
        case "/": "_"
        case "=": nil
        default: character
        }
      })
  }

  init?(base64URL text: String) {
    let base64 = text.map { (character: Character) -> Character in
      switch character {
      case "-": "+"
      case "_": "/"
      default: character
      }
    }
    let padding = String(repeating: "=", count: (4 - base64.count % 4) % 4)
    self.init(base64Encoded: String(base64) + padding)
  }
}

extension UUID {
  public var bytes: Data { withUnsafeBytes(of: uuid) { Data($0) } }
}
