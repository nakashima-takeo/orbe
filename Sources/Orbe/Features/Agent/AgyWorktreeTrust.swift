import Foundation

enum AgyWorktreeTrust {
  private struct Settings: Codable {
    let trustedWorkspaces: [String]
  }

  private static let settingsLimit = 1 << 20
  // 1.5.31 以前の agy は、起動するだけで利用者の settings.json を書き直す。
  private static let oldestVersion = [1, 5, 32]

  static func arguments(trusting folder: String) -> [String] {
    let encoder = JSONEncoder()
    encoder.outputFormatting = .withoutEscapingSlashes
    guard let data = try? encoder.encode(Settings(trustedWorkspaces: [folder])),
      let json = String(bytes: data, encoding: .utf8)
    else { return [] }
    return ["--settings", json]
  }

  static func isSupported(versionOutput: Data) -> Bool? {
    guard let text = String(bytes: versionOutput, encoding: .utf8) else { return nil }
    let parts = text.trimmingCharacters(in: .whitespacesAndNewlines)
      .split(separator: ".", omittingEmptySubsequences: false)
    let version = parts.compactMap { part in
      part.allSatisfy { $0.isASCII && $0.isNumber } ? Int(part) : nil
    }
    guard parts.count == oldestVersion.count, version.count == parts.count else { return nil }
    return !version.lexicographicallyPrecedes(oldestVersion)
  }

  static func folderToTrust(startingIn folder: String, settings: URL) -> String? {
    guard let checkout = mainCheckout(ofWorktreeAt: folder),
      trustedFolders(in: settings).contains(checkout)
    else { return nil }
    return realPath(folder)
  }

  private static func mainCheckout(ofWorktreeAt folder: String) -> HarnessRepositoryScope? {
    let gitDir = "/.git"
    guard let target = HarnessRepositoryTarget.resolve(existingFolder: folder),
      target.scope.kind == .git, target.scope.path.hasSuffix(gitDir),
      let worktree = HarnessRepositoryScope.directory(target.worktreeRoot),
      worktree == HarnessRepositoryScope.directory(target.folder),
      let checkout = HarnessRepositoryScope.directory(
        String(target.scope.path.dropLast(gitDir.count))),
      checkout != worktree
    else { return nil }
    return checkout
  }

  private static func trustedFolders(in settings: URL) -> [HarnessRepositoryScope] {
    guard
      case .loaded(_, let data) = AgentRecordFile.read(at: settings.path, maxBytes: settingsLimit),
      let trusted = try? JSONDecoder().decode(Settings.self, from: data).trustedWorkspaces
    else { return [] }
    return trusted.compactMap { path in
      HarnessRepositoryTarget.expandPathResolvingSymlinks(path)
        .map(HarnessRepositoryScope.canonicalizeMacOSPrefix)
        .flatMap(HarnessRepositoryScope.directory)
    }
  }

  // agy は、カレントフォルダの実際のパスと、文字列で比べる。
  private static func realPath(_ path: String) -> String? {
    guard let resolved = realpath(path, nil) else { return nil }
    defer { free(resolved) }
    return String(cString: resolved)
  }
}
