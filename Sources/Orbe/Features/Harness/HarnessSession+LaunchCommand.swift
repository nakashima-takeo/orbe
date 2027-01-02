import Foundation

extension HarnessSession {
  static func launchCommand(
    of kind: HarnessAgentKind, host: HarnessSessionHost
  ) async throws -> HarnessAdapterCommand {
    try requireLaunchable(host)
    let command = try await host.adapterLauncher(kind)
    try Task.checkCancellation()
    try requireLaunchable(host)
    return command.inDirectory(host.cwd)
  }

  static func launchBlocker(
    in folder: String, isTrusted: (HarnessRepositoryTarget) -> Bool
  ) -> HarnessHubError? {
    guard let target = HarnessRepositoryTarget.resolve(existingFolder: folder) else {
      return .folderMissing(folder)
    }
    return isTrusted(target) ? nil : .repositoryUntrusted(target)
  }

  private static func requireLaunchable(_ host: HarnessSessionHost) throws(HarnessHubError) {
    if let blocker = launchBlocker(in: host.cwd, isTrusted: host.contextProvider.isTrusted) {
      throw blocker
    }
  }
}
