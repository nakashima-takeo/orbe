import Foundation

struct FileIconTheme {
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

  func icon(forFolder name: String, isOpen: Bool) -> String {
    let name = name.lowercased()
    return isOpen
      ? folderNamesExpanded[name] ?? folderExpanded
      : folderNames[name] ?? folder
  }
}
