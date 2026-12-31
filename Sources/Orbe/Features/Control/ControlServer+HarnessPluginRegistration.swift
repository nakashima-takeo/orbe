import Foundation

enum HarnessPluginRegistrationRequest: Equatable {
  case folder(String)
  case repository(HarnessPluginRemoteInput, plugins: [String], autoUpdate: Bool)
}

protocol ControlHarnessPluginTarget: AnyObject {
  @MainActor func controlHarnessPluginRegister(_ request: HarnessPluginRegistrationRequest) async
    -> Result<Any, ControlError>
  @MainActor func controlHarnessPluginUpdate(plugin: String) async -> Result<Any, ControlError>
  @MainActor func controlHarnessPluginAutoUpdateSet(plugin: String, enabled: Bool) async
    -> Result<Any, ControlError>
  @MainActor func controlHarnessPluginUnregister(plugin: String) async -> Result<Any, ControlError>
}

extension ControlServer {
  static let harnessPluginRegistrationVerbs: [String: ControlVerb] = [
    "harness_plugin_register": ControlVerb(
      [
        "path": .absolutePath, "repository": .string, "plugins": .strings, "autoUpdate": .bool,
      ], .task(harnessPluginRegister)),
    "harness_plugin_update": ControlVerb(["plugin": .string], .task(harnessPluginUpdate)),
    "harness_plugin_auto_update_set": ControlVerb(
      ["plugin": .string, "enabled": .bool], .task(harnessPluginAutoUpdateSet)),
    "harness_plugin_unregister": ControlVerb(["plugin": .string], .task(harnessPluginUnregister)),
  ]

  @MainActor private static func harnessPluginRegister(
    _ target: ControlHarnessPluginTarget, _ p: ControlParams
  ) async throws(ControlError) -> Result<Any, ControlError> {
    await target.controlHarnessPluginRegister(try p.harnessPluginRegistrationRequest())
  }

  @MainActor private static func harnessPluginUpdate(
    _ target: ControlHarnessPluginTarget, _ p: ControlParams
  ) async throws(ControlError) -> Result<Any, ControlError> {
    await target.controlHarnessPluginUpdate(plugin: try p.harnessPluginName())
  }

  @MainActor private static func harnessPluginAutoUpdateSet(
    _ target: ControlHarnessPluginTarget, _ p: ControlParams
  ) async throws(ControlError) -> Result<Any, ControlError> {
    let plugin = try p.harnessPluginName()
    guard let enabled = try p.optionalBool("enabled") else { throw p.missing("enabled") }
    return await target.controlHarnessPluginAutoUpdateSet(plugin: plugin, enabled: enabled)
  }

  @MainActor private static func harnessPluginUnregister(
    _ target: ControlHarnessPluginTarget, _ p: ControlParams
  ) async throws(ControlError) -> Result<Any, ControlError> {
    await target.controlHarnessPluginUnregister(plugin: try p.harnessPluginName())
  }
}

extension ControlParams {
  fileprivate func harnessPluginName() throws(ControlError) -> String {
    try harnessPluginName(string("plugin"))
  }

  fileprivate func harnessPluginRegistrationRequest() throws(ControlError)
    -> HarnessPluginRegistrationRequest
  {
    let path = try optionalAbsolutePath("path")
    let repository = try optionalString("repository")
    let plugins = try optionalStrings("plugins")
    let autoUpdate = try optionalBool("autoUpdate")
    switch (path, repository) {
    case (let path?, nil):
      guard plugins == nil else { throw invalid("plugins", "path takes no plugins") }
      guard autoUpdate != true else { throw invalid("autoUpdate", "path takes no autoUpdate") }
      return .folder(path)
    case (nil, let repository?):
      guard let input = HarnessPluginRemoteInput(repository) else {
        throw invalid("repository", "pass owner/repo, or an https or SSH URL")
      }
      return .repository(input, plugins: plugins ?? [], autoUpdate: autoUpdate ?? false)
    case (nil, nil): throw missing("path or repository")
    case (_?, _?): throw invalid("repository", "pass only one of path and repository")
    }
  }
}
