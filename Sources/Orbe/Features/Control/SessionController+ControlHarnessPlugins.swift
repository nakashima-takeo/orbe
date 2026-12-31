import Foundation

extension SessionController {
  func controlHarnessPluginRegister(_ request: HarnessPluginRegistrationRequest) async
    -> Result<Any, ControlError>
  {
    if case .folder(let path) = request,
      let rejection = ControlDirectory.rejection("path", path)
    {
      return .failure(rejection)
    }
    return await changeHarnessPlugins { coordinator in
      switch request {
      case .folder(let path):
        let registered = try await Self.cancellableValue(of: coordinator.registerLocal(path))
        return HarnessControlJSON.pluginRegistration(.init(registered: [registered]))
      case .repository(let input, let plugins, let autoUpdate):
        let progress = HarnessPluginProgress()
        let fetch = try await Self.cancellableValue(
          of: coordinator.fetch(input, mode: .detached, progress: progress))
        if plugins.isEmpty, let choices = coordinator.selectionRequired(for: fetch),
          choices.contains(where: { $0.obstacle == nil })
        {
          coordinator.discard(fetch)
          return HarnessControlJSON.pluginSelection(choices)
        }
        return HarnessControlJSON.pluginRegistration(
          try await Self.cancellableValue(
            of: coordinator.register(
              fetch, plugins: plugins, autoUpdate: autoUpdate, mode: .detached, progress: progress))
        )
      }
    }
  }

  func controlHarnessPluginUpdate(plugin: String) async -> Result<Any, ControlError> {
    await changeHarnessPlugins { coordinator in
      let result = try await coordinator.update(plugin).value
      return [
        "ok": true, "plugin": plugin, "updated": result.commit != result.previousCommit,
        "commit": result.commit, "previousCommit": result.previousCommit,
      ]
    }
  }

  func controlHarnessPluginAutoUpdateSet(plugin: String, enabled: Bool) async
    -> Result<Any, ControlError>
  {
    await changeHarnessPlugins { coordinator in
      try coordinator.setAutoUpdate(plugin, enabled)
      return ["ok": true, "plugin": plugin, "autoUpdate": enabled]
    }
  }

  func controlHarnessPluginUnregister(plugin: String) async -> Result<Any, ControlError> {
    await changeHarnessPlugins { coordinator in
      try coordinator.unregister(plugin)
      return ["ok": true, "plugin": plugin]
    }
  }

  @MainActor
  private func changeHarnessPlugins(
    _ body: @MainActor (HarnessPluginCoordinator) async throws -> [String: Any]
  ) async -> Result<Any, ControlError> {
    guard !isTerminatingHarness else { return .failure(ControlServer.applicationTerminating) }
    let store = harnessConfigStore
    guard store.isAvailable else { return .failure(Self.harnessConfigUnavailable(store)) }
    do {
      return .success(try await body(harnessRuntime.pluginCoordinator))
    } catch {
      guard !isTerminatingHarness else { return .failure(ControlServer.applicationTerminating) }
      guard store.isAvailable else { return .failure(Self.harnessConfigUnavailable(store)) }
      return .failure(Self.controlError(HarnessPluginError.normalized(error)))
    }
  }

  private static func cancellableValue<Value: Sendable>(
    of task: Task<Value, Error>
  ) async throws -> Value {
    try await withTaskCancellationHandler {
      try await task.value
    } onCancel: {
      task.cancel()
    }
  }

  private static func controlError(_ error: HarnessPluginError) -> ControlError {
    let code =
      switch error {
      case .notRegistered: -32004
      case .notUpdatable: -32602
      default: -32000
      }
    return ControlError(code: code, message: error.message(.en))
  }
}
