import Foundation

/// アイコンテーマの対応表（VS Code のアイコンテーマの形式の `theme.json`）。ファイルの名前からアイコンの名前を引く。
/// 引く順は、名前の完全一致（`fileNames`）→ 拡張子（`fileExtensions`。長い拡張子が先）→ 汎用のファイル（`file`）。
/// 大文字と小文字は区別しない。言語による対応（`languageIds`）は Orbe に言語の判定が無いので読まない。
struct FileIconTheme {
  /// 汎用のファイルのアイコンの名前。
  let file: String
  private let fileNames: [String: String]
  private let fileExtensions: [String: String]

  private struct Definition: Decodable {
    let file: String
    let fileNames: [String: String]
    let fileExtensions: [String: String]
  }

  init?(json: Data) {
    guard let definition = try? JSONDecoder().decode(Definition.self, from: json) else {
      return nil
    }
    let lowercased = { (table: [String: String]) in
      Dictionary(
        table.map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: { first, _ in first })
    }
    file = definition.file
    fileNames = lowercased(definition.fileNames)
    fileExtensions = lowercased(definition.fileExtensions)
  }

  /// ファイルの名前（パスを含まない）に当たるアイコンの名前。
  func icon(forFile name: String) -> String {
    let name = name.lowercased()
    if let icon = fileNames[name] { return icon }
    var rest = Substring(name)
    while let dot = rest.firstIndex(of: ".") {
      rest = rest[rest.index(after: dot)...]
      if let icon = fileExtensions[String(rest)] { return icon }
    }
    return file
  }
}
