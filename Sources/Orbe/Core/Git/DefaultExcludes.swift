import Foundation

enum DefaultExcludes {
  static let directories = [
    "node_modules", "bower_components", ".git", ".svn", ".hg", ".jj",
  ]
  static let files = [".DS_Store", "Thumbs.db"]
  static let extensions = ["code-search"]

  static func containsDirectory(_ relativePath: String) -> Bool {
    relativePath.split(separator: "/").contains { directories.contains(String($0)) }
  }

  static func contains(_ relativePath: String) -> Bool {
    let components = relativePath.split(separator: "/").map(String.init)
    guard let name = components.last else { return false }
    return components.dropLast().contains(where: directories.contains)
      || files.contains(name)
      || extensions.contains((name as NSString).pathExtension)
  }
}
