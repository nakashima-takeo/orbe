import Foundation

struct FolderSuggestion: Equatable, Identifiable {
  let name: String
  let fullPath: String
  let isRepo: Bool

  var id: String { fullPath }
}

enum FolderSuggestions {
  static func compute(input: String, fileManager: FileManager = .default) -> [FolderSuggestion] {
    let (parent, key) = split(input)
    guard !parent.isEmpty, let entries = try? fileManager.contentsOfDirectory(atPath: parent) else {
      return []
    }

    let lowerKey = key.lowercased()
    let includeHidden = key.hasPrefix(".")

    return
      entries
      .compactMap { entryName -> FolderSuggestion? in
        if !includeHidden, entryName.hasPrefix(".") { return nil }
        if !lowerKey.isEmpty, !entryName.lowercased().hasPrefix(lowerKey) { return nil }
        let full = (parent as NSString).appendingPathComponent(entryName)
        var isDir: ObjCBool = false
        guard fileManager.fileExists(atPath: full, isDirectory: &isDir), isDir.boolValue else {
          return nil
        }
        let dotGit = (full as NSString).appendingPathComponent(".git")
        return FolderSuggestion(
          name: entryName, fullPath: full, isRepo: fileManager.fileExists(atPath: dotGit))
      }
      .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
  }

  private static func split(_ input: String) -> (parent: String, key: String) {
    let parentRaw: String
    let key: String
    if input.hasSuffix("/") {
      let dropped = String(input.dropLast())
      parentRaw = dropped.isEmpty ? "/" : dropped
      key = ""
    } else if input == "~" {
      parentRaw = "~"
      key = ""
    } else {
      let ns = input as NSString
      parentRaw = ns.deletingLastPathComponent
      key = ns.lastPathComponent
    }
    return ((parentRaw as NSString).expandingTildeInPath, key)
  }
}
