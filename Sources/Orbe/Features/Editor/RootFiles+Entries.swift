import Foundation
import OrbeEditorCore

extension RootFiles {
  struct Entry: Equatable {
    let name: String
    let url: URL
    let isDirectory: Bool
  }

  enum Error: Swift.Error, Equatable {
    case alreadyExists(URL)
  }

  func relativePath(of url: URL) -> String? {
    let path = GitWorktreeRoot.normalizedPath(url.path)
    guard path.hasPrefix(root + "/") else { return nil }
    return String(path.dropFirst(root.count + 1))
  }

  nonisolated static func isListed(_ name: String) -> Bool {
    name != ".git"
  }

  func entries(of directory: URL) throws -> [Entry] {
    try FileManager.default.contentsOfDirectory(
      at: directory, includingPropertiesForKeys: [.isDirectoryKey], options: []
    )
    .filter { Self.isListed($0.lastPathComponent) }
    .map { found in
      let name = found.lastPathComponent
      let isDirectory =
        (try? found.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
      return Entry(
        name: name, url: directory.appendingPathComponent(name, isDirectory: isDirectory),
        isDirectory: isDirectory)
    }
    .sorted { FileNameOrder.precedes($0.name, $1.name) }
  }

  nonisolated static func onlyChildDirectory(of directory: URL) -> String? {
    var only: String?
    var isOnly = true
    forEachChild(of: directory.path) { name, isDirectory in
      guard only == nil, isDirectory else {
        isOnly = false
        return false
      }
      only = name
      return true
    }
    return isOnly ? only : nil
  }

  nonisolated static func forEachChild(of path: String, _ body: (String, Bool) -> Bool) {
    guard let stream = opendir(path) else { return }
    defer { closedir(stream) }
    while let entry = readdir(stream) {
      guard let name = String(validating: DirectoryEntry.nameBytes(entry), as: UTF8.self),
        name != ".", name != "..", isListed(name)
      else {
        continue
      }
      var type = entry.pointee.d_type
      if type == UInt8(DT_UNKNOWN) {
        var info = stat()
        guard lstat(path + "/" + name, &info) == 0 else { continue }
        type = info.st_mode & S_IFMT == S_IFDIR ? UInt8(DT_DIR) : UInt8(DT_REG)
      }
      if !body(name, type == UInt8(DT_DIR)) { return }
    }
  }

  func createFile(at url: URL) throws {
    do {
      try Data().write(to: url, options: .withoutOverwriting)
    } catch CocoaError.fileWriteFileExists {
      throw Error.alreadyExists(url)
    }
  }

  func createDirectory(at url: URL) throws {
    guard !Self.exists(url) else { throw Error.alreadyExists(url) }
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
  }

  func appendToGitIgnore(_ line: String) throws {
    try GitIgnoreFile.append(
      line, to: URL(fileURLWithPath: root).appendingPathComponent(".gitignore"))
    requestStatusRefresh()
  }

  nonisolated static func move(_ move: PathMove) throws {
    if renamex_np(move.from, move.to, UInt32(RENAME_EXCL)) == 0 { return }
    let code = errno
    guard code == ENOTSUP else { throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO) }
    try FileManager.default.moveItem(atPath: move.from, toPath: move.to)
  }

  private static func exists(_ url: URL) -> Bool {
    (try? FileManager.default.attributesOfItem(atPath: url.path)) != nil
  }
}
