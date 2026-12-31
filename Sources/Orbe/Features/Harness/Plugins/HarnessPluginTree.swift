import Foundation

struct HarnessPluginTree: Sendable {
  struct File: Equatable, Sendable {
    let object: String
    let path: String
    let isLink: Bool
  }

  private static let linkMode = "120000"
  private static let fileType = "blob"

  private let files: [File]
  private let folders: Set<String>

  init(listing: Data) {
    var files: [File] = []
    var folders: Set<String> = [""]
    for record in listing.split(separator: 0) {
      guard let text = String(validating: record, as: UTF8.self),
        let tab = text.firstIndex(of: "\t")
      else { continue }
      let fields = text[..<tab].split(separator: " ")
      guard fields.count == 3, fields[1] == Self.fileType else { continue }
      let path = String(text[text.index(after: tab)...])
      files.append(
        File(object: String(fields[2]), path: path, isLink: fields[0] == Self.linkMode))
      var folder = Self.parent(of: path)
      while folders.insert(folder).inserted { folder = Self.parent(of: folder) }
    }
    self.files = files
    self.folders = folders
  }

  func contains(folder: [String]) -> Bool {
    folders.contains(folder.joined(separator: "/"))
  }

  func contains(file path: String) -> Bool {
    files.contains { $0.path == path }
  }

  func links(in folder: [String]) -> [String] {
    files.lazy.filter { $0.isLink && Self.isInside($0.path, folder) }.map(\.path)
  }

  func objectsToCheckOut(_ requested: [[String]]) -> Set<String> {
    let ancestors = Set(
      requested.flatMap { folder in folder.indices.map { folder[..<$0].joined(separator: "/") } })
    return Set(
      files.lazy.filter { file in
        ancestors.contains(Self.parent(of: file.path))
          || requested.contains { Self.isInside(file.path, $0) }
      }.map(\.object))
  }

  private static func isInside(_ path: String, _ folder: [String]) -> Bool {
    folder.isEmpty || path.utf8.starts(with: "\(folder.joined(separator: "/"))/".utf8)
  }

  private static func parent(of path: String) -> String {
    path.utf8.lastIndex(of: UInt8(ascii: "/")).map { String(path[..<$0]) } ?? ""
  }
}
