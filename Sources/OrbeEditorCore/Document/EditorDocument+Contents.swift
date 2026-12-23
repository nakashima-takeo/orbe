import CryptoKit
import Foundation

extension EditorDocument {
  /// ファイルから読んだ内容。本文のほかに、ディスクの姿と BOM の有無を持つ（文書がそのまま引き継ぐ）。
  public struct Contents {
    public let text: String
    let digest: SHA256Digest
    let hasBOM: Bool
  }

  static let bom = Data([0xEF, 0xBB, 0xBF])

  /// ファイルを UTF-8 として読む。読めない・UTF-8 でないは throw。先頭の BOM は本文に含めない。
  public static func read(_ url: URL) throws -> Contents {
    guard let data = try? Data(contentsOf: url) else { throw EditorDocumentError.unreadable(url) }
    let hasBOM = data.starts(with: bom)
    guard let text = String(data: hasBOM ? data.dropFirst(bom.count) : data, encoding: .utf8)
    else { throw EditorDocumentError.notUTF8(url) }
    return Contents(text: text, digest: SHA256.hash(data: data), hasBOM: hasBOM)
  }

  /// `data` をファイルへ書く。無くなった途中のフォルダは、持ち主が許せば（`mayRecreateFolders`）作り直す。
  func write(_ data: Data) throws {
    if mayRecreateFolders() {
      try FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    }
    try data.write(to: url, options: .atomic)
  }

  /// `surface` は、まだ文書と結ばれていない面。ロープは読んだ内容から組み、面は結ばれたときに写しを引く。構文の裏の仕事はここで起き、
  /// 全体の解析と先頭の画面ぶんの役割を作り始める（待たない）。
  public convenience init(
    url: URL, contents: Contents, surface: any TextSurface, registry: LanguageRegistry
  ) {
    self.init(
      url: url, contents: contents, surface: surface, registry: registry,
      quietDelay: SyntaxWorker.quietDelay)
  }
}
