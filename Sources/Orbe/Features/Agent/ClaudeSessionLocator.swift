import Darwin
import Foundation
import OrbeSessionLog

final class ClaudeSessionLocator {
  enum Location {
    case found(String)
    case missing
    case error
  }

  private let projectsDir: URL
  private var knownPaths: [String: String] = [:]

  init(projectsDir: URL) {
    self.projectsDir = projectsDir
  }

  static func encodeProjectDir(_ path: String) -> String {
    String(
      path.unicodeScalars.map { scalar in
        let v = scalar.value
        let allowed =
          (v >= 0x30 && v <= 0x39)
          || (v >= 0x41 && v <= 0x5A)
          || (v >= 0x61 && v <= 0x7A)
          || v == 0x2D
        return allowed ? Character(scalar) : "-"
      })
  }

  func locate(sessionId: String, cwdHints: [String]) -> Location {
    if let known = knownPaths[sessionId] {
      if access(known, F_OK) == 0 { return .found(known) }
      if !AgentRecordFile.isMissing(errno) { return .error }
      knownPaths.removeValue(forKey: sessionId)
    }
    var sawError = false
    let fileName = "\(sessionId).jsonl"
    for cwd in Self.expand(cwdHints) {
      let candidate = path(inProjectDir: Self.encodeProjectDir(cwd), fileName: fileName)
      if access(candidate, F_OK) == 0 {
        knownPaths[sessionId] = candidate
        return .found(candidate)
      }
      if !AgentRecordFile.isMissing(errno) { sawError = true }
    }
    switch scanProjectDirs(fileName: fileName) {
    case .found(let path):
      knownPaths[sessionId] = path
      return .found(path)
    case .error:
      return .error
    case .missing:
      return sawError ? .error : .missing
    }
  }

  func watchTarget(sessionId: String, cwdHints: [String]) -> String? {
    guard AgentSessionId.isSafe(sessionId) else { return nil }
    if let known = knownPaths[sessionId] { return known }
    guard let primaryCwd = Self.expand(cwdHints).first else { return nil }
    return path(
      inProjectDir: Self.encodeProjectDir(primaryCwd), fileName: "\(sessionId).jsonl")
  }

  func forget(_ sessionId: String) {
    knownPaths.removeValue(forKey: sessionId)
  }

  func prune(activeIds: Set<String>) {
    knownPaths = knownPaths.filter { activeIds.contains($0.key) }
  }

  private func path(inProjectDir name: String, fileName: String) -> String {
    projectsDir.appendingPathComponent(name, isDirectory: true)
      .appendingPathComponent(fileName).path
  }

  private func scanProjectDirs(fileName: String) -> Location {
    guard let dir = opendir(projectsDir.path) else {
      return AgentRecordFile.isMissing(errno) ? .missing : .error
    }
    defer { closedir(dir) }

    var names: [String] = []
    while let entry = readdir(dir) {
      guard let name = String(validating: DirectoryEntry.nameBytes(entry), as: UTF8.self),
        name != ".", name != ".."
      else { continue }
      names.append(name)
    }
    names.sort()

    var sawError = false
    for name in names {
      let candidate = path(inProjectDir: name, fileName: fileName)
      if access(candidate, F_OK) == 0 { return .found(candidate) }
      if !AgentRecordFile.isMissing(errno) { sawError = true }
    }
    return sawError ? .error : .missing
  }

  private static func expand(_ cwdHints: [String]) -> [String] {
    var result: [String] = []
    var seen: Set<String> = []
    for raw in cwdHints where !raw.isEmpty {
      if let resolved = resolveRealPath(raw), seen.insert(resolved).inserted {
        result.append(resolved)
      }
      if seen.insert(raw).inserted {
        result.append(raw)
      }
    }
    return result
  }

  private static func resolveRealPath(_ path: String) -> String? {
    guard let ptr = realpath(path, nil) else { return nil }
    defer { free(ptr) }
    return String(cString: ptr)
  }
}
