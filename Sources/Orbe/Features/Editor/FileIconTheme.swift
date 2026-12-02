import Foundation

/// アイコンテーマの対応表（VS Code のアイコンテーマの形式の `theme.json`）。ファイルとフォルダの名前からアイコンの名前を引く。
/// ファイルは、名前の完全一致（`fileNames`）→ 拡張子（`fileExtensions`。長い拡張子が先）→ 汎用のファイル（`file`）の順に
/// 引く。フォルダは、開閉ごとに名前の完全一致（`folderNames`・`folderNamesExpanded`）→ 汎用のフォルダ（`folder`・
/// `folderExpanded`）の順に引く。大文字と小文字は区別しない。言語による対応（`languageIds`）は Orbe に言語の判定が無いので
/// 読まない。ルートフォルダの対応（`rootFolder`）は、ツリーがルートの直下から始まるので読まない。
struct FileIconTheme {
  /// 汎用のファイルのアイコンの名前。
  let file: String
  private let fileNames: [String: String]
  private let fileExtensions: [String: String]
  private let folder: String
  private let folderExpanded: String
  private let folderNames: [String: String]
  private let folderNamesExpanded: [String: String]

  private struct Definition: Decodable {
    let file: String
    let fileNames: [String: String]
    let fileExtensions: [String: String]
    let folder: String
    let folderExpanded: String
    let folderNames: [String: String]
    let folderNamesExpanded: [String: String]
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
    folder = definition.folder
    folderExpanded = definition.folderExpanded
    folderNames = lowercased(definition.folderNames)
    folderNamesExpanded = lowercased(definition.folderNamesExpanded)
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

  /// フォルダの名前（パスを含まない）と開閉に当たるアイコンの名前。
  func icon(forFolder name: String, isOpen: Bool) -> String {
    let name = name.lowercased()
    return isOpen
      ? folderNamesExpanded[name] ?? folderExpanded
      : folderNames[name] ?? folder
  }
}
