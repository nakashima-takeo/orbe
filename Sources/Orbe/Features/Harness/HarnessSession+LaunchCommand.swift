import Foundation

extension HarnessSession {
  /// `kind` の CLI の起動コマンド。解決が導入の完了を待つ間に、フォルダが無くなることがあるので、待った後にも確かめる。
  static func launchCommand(
    of kind: HarnessAgentKind, host: HarnessSessionHost
  ) async throws -> HarnessAdapterCommand {
    try requireFolder(host.cwd)
    let command = try await host.adapterLauncher(kind)
    try Task.checkCancellation()
    try requireFolder(host.cwd)
    return command
  }

  /// フォルダが無いと、役割の解決にも CLI の起動にも別の理由で失敗するので、どちらよりも先に確かめる。
  private static func requireFolder(_ folder: String) throws(HarnessHubError) {
    var isDirectory: ObjCBool = false
    guard FileManager.default.fileExists(atPath: folder, isDirectory: &isDirectory),
      isDirectory.boolValue
    else { throw .folderMissing(folder) }
  }
}
