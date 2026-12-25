import Foundation

extension HarnessSession {
  static func launchCommand(
    of kind: HarnessAgentKind, host: HarnessSessionHost
  ) async throws -> HarnessAdapterCommand {
    try requireFolder(host.cwd)
    let command = try await host.adapterLauncher(kind)
    try Task.checkCancellation()
    try requireFolder(host.cwd)
    return command
  }

  private static func requireFolder(_ folder: String) throws(HarnessHubError) {
    var isDirectory: ObjCBool = false
    guard FileManager.default.fileExists(atPath: folder, isDirectory: &isDirectory),
      isDirectory.boolValue
    else { throw .folderMissing(folder) }
  }
}
