import CryptoKit
import Foundation

extension EditorDocument {
  public struct Contents {
    public let text: String
    let digest: SHA256Digest
    let hasBOM: Bool
  }

  static let bom = Data([0xEF, 0xBB, 0xBF])

  public static func read(_ url: URL) throws -> Contents {
    guard let data = try? Data(contentsOf: url) else { throw EditorDocumentError.unreadable(url) }
    let hasBOM = data.starts(with: bom)
    guard let text = String(data: hasBOM ? data.dropFirst(bom.count) : data, encoding: .utf8)
    else { throw EditorDocumentError.notUTF8(url) }
    return Contents(text: text, digest: SHA256.hash(data: data), hasBOM: hasBOM)
  }

  func write(_ data: Data) throws {
    if mayRecreateFolders() {
      try FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    }
    try data.write(to: url, options: .atomic)
  }

  public convenience init(
    url: URL, contents: Contents, surface: any TextSurface, registry: LanguageRegistry
  ) {
    self.init(
      url: url, contents: contents, surface: surface, registry: registry,
      quietDelay: SyntaxWorker.quietDelay)
  }
}
