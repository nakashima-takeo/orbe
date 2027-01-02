import Foundation

enum AgyWorktreeTrust {
  private struct Settings: Codable {
    let trustedWorkspaces: [String]
  }

  private static let settingsLimit = 1 << 20
  // --settings が加わった版は agy の変更履歴に無いので、再開に初回入力を添えるときの前提と同じ版にそろえる。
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
    guard let real = realPath(folder),
      let checkout = mainCheckout(ofWorktreeAt: real).flatMap(realPath),
      trustedFolders(in: settings).contains(where: { $0.utf8.elementsEqual(checkout.utf8) })
    else { return nil }
    return real
  }

  private static func mainCheckout(ofWorktreeAt folder: String) -> String? {
    let gitDir = "/.git"
    guard let target = HarnessRepositoryTarget.resolve(existingFolder: folder),
      target.scope.kind == .git, target.scope.path.hasSuffix(gitDir),
      let worktree = HarnessRepositoryScope.directory(target.worktreeRoot),
      worktree == HarnessRepositoryScope.directory(target.folder),
      let checkout = HarnessRepositoryScope.directory(
        String(target.scope.path.dropLast(gitDir.count))),
      checkout != worktree
    else { return nil }
    return checkout.path
  }

  private static func trustedFolders(in settings: URL) -> [String] {
    guard
      case .loaded(_, let data) = AgentRecordFile.read(at: settings.path, maxBytes: settingsLimit),
      let trusted = try? JSONDecoder().decode(Settings.self, from: data).trustedWorkspaces
    else { return [] }
    return trusted
  }

  // agy は、カレントフォルダの実際のパスと、文字列で比べる。
  private static func realPath(_ path: String) -> String? {
    guard let resolved = realpath(path, nil) else { return nil }
    defer { free(resolved) }
    return String(cString: resolved)
  }
}
