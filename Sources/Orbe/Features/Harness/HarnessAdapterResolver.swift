import Foundation

/// 3 段階優先順（カスタム設定 → 管理導入先 `harness/adapters/<kind>/versions/<UUID>/` → `ShellPATH` 検出）で
/// 外部 ACP アダプタの起動コマンドを一貫解決する。カスタム不正・管理導入物破損・`node` 欠落は fail-closed。
struct HarnessAdapterResolver: Sendable {
  private let customAdaptersFolder: (@Sendable () -> URL?)?
  let pathProvider: @Sendable () -> String
  let baseEnvironment: [String: String]?

  init(
    adaptersFolder: (@Sendable () -> URL?)? = nil,
    pathProvider: @escaping @Sendable () -> String = { ShellPATH.shared.value(wait: .bounded) },
    baseEnvironment: [String: String]? = nil
  ) {
    self.customAdaptersFolder = adaptersFolder
    self.pathProvider = pathProvider
    self.baseEnvironment = baseEnvironment
  }

  func resolveCommand(
    for kind: HarnessAgentKind,
    settings: EffectiveSettings
  ) throws -> HarnessAdapterCommand {
    try resolveCommand(for: kind, settings: settings, path: pathProvider())
  }

  /// 親セッションの既定 CLI 種別を解決する。
  /// 明示設定時はその種別へ固定し、未設定時は `claude > codex > agy` 順で解決できた最初を返す。
  func resolveDefaultKind(settings: EffectiveSettings) -> Result<
    HarnessAgentKind, HarnessAdapterError
  > {
    if let configured = settings[SettingKeys.harnessDefaultAgent].flatMap(
      HarnessAgentKind.init(rawValue:))
    {
      return .success(configured)
    }
    let shellPATH = pathProvider()
    var firstNonMissingError: HarnessAdapterError?
    for kind in HarnessAgentKind.allCases {
      do {
        _ = try resolveCommand(for: kind, settings: settings, path: shellPATH)
        return .success(kind)
      } catch let error as HarnessAdapterError {
        if case .adapterNotInstalled = error { continue }
        firstNonMissingError = firstNonMissingError ?? error
      } catch {
        firstNonMissingError = firstNonMissingError ?? .ioFailure(error.localizedDescription)
      }
    }
    return .failure(firstNonMissingError ?? .noAdapterInstalled)
  }

  /// 取得済みのアダプタ診断から、`resolveDefaultKind(settings:)` と同じ規則で既定 CLI を解決する（I/O なし）。
  static func resolveDefaultKind(
    from statuses: [HarnessAgentKind: HarnessAdapterStatus],
    settings: EffectiveSettings
  ) -> Result<HarnessAgentKind, HarnessAdapterError> {
    if let configured = settings[SettingKeys.harnessDefaultAgent].flatMap(
      HarnessAgentKind.init(rawValue:))
    {
      return .success(configured)
    }
    var firstNonMissingError: HarnessAdapterError?
    for kind in HarnessAgentKind.allCases {
      guard let status = statuses[kind] else { continue }
      if status.isAvailable { return .success(kind) }
      if let error = status.resolutionError, !error.isMissingAdapter {
        firstNonMissingError = firstNonMissingError ?? error
      }
    }
    return .failure(firstNonMissingError ?? .noAdapterInstalled)
  }

  /// 子・孫の起動や休眠子の `session/resume` 再接続のたびに最新 `EffectiveSettings` を動的評価する。
  func makeLauncher(
    settingsProvider: @escaping () -> EffectiveSettings
  ) -> HarnessAdapterLauncher {
    { kind in
      try self.resolveCommand(for: kind, settings: settingsProvider())
    }
  }

  func inspect(
    for kind: HarnessAgentKind,
    settings: EffectiveSettings,
    path: String? = nil,
    registry: HarnessRegistrySnapshot? = nil
  ) -> HarnessAdapterStatus {
    let shellPATH = path ?? pathProvider()
    let customRaw = settings[SettingKeys.harnessAdapterCommand(for: kind)]
    let toolchain = HarnessNodeToolchain.resolve(in: shellPATH)
    let detectedPath = HarnessProcess.resolveExecutable(kind.pathExecutable, path: shellPATH)
    let lookup = lookupManaged(for: kind)

    let managedState: HarnessManagedAdapterState
    let updateState: HarnessAdapterUpdateState?
    switch lookup {
    case .notInstalled:
      managedState = .notInstalled
      updateState = nil
    case .installed(let verified):
      managedState = .installed(verified.manifest)
      updateState = registry?.entry(for: kind).map {
        HarnessAdapterUpdateState.evaluate(
          installed: verified.manifest.version, available: $0.version)
      }
    case .corrupt(let error):
      managedState = .corrupt(error)
      updateState = nil
    }

    let resolution = evaluateActiveSource(
      kind: kind,
      customRaw: customRaw,
      managedLookup: lookup,
      detectedPath: detectedPath,
      nodeAvailable: toolchain.node != nil
    )

    return HarnessAdapterStatus(
      kind: kind,
      customCommand: customRaw,
      managedState: managedState,
      detectedPath: detectedPath,
      nodeToolchain: toolchain,
      activeSource: resolution.source,
      updateState: updateState,
      resolutionError: resolution.error
    )
  }

  private func resolveCommand(
    for kind: HarnessAgentKind,
    settings: EffectiveSettings,
    path shellPATH: String
  ) throws -> HarnessAdapterCommand {
    try resolveCommand(
      for: kind,
      customCommand: settings[SettingKeys.harnessAdapterCommand(for: kind)],
      path: shellPATH
    )
  }

  /// 設定済みカスタムコマンド（`nil` は未設定）と解決済み `ShellPATH` から起動コマンドを解決する。
  func resolveCommand(
    for kind: HarnessAgentKind,
    customCommand: String?,
    path shellPATH: String
  ) throws -> HarnessAdapterCommand {
    if let rawCustom = customCommand {
      switch AgentLaunchCommand.normalizeAndCheckSyntax(rawCustom) {
      case .failure(let error):
        throw HarnessAdapterError.invalidCustomCommand(kind, String(describing: error))
      case .success(let normalized):
        let env = composeEnvironment(for: kind, manifestEnv: [:], shellPATH: shellPATH)
        return HarnessAdapterCommand(
          executable: "/bin/sh",
          arguments: ["-c", "--", normalized + " \"$@\"", "_"],
          environment: env
        )
      }
    }

    switch lookupManaged(for: kind) {
    case .notInstalled:
      break
    case .corrupt(let error):
      throw error
    case .installed(let verified):
      return try commandForManaged(verified, kind: kind, shellPATH: shellPATH)
    }

    if let resolved = HarnessProcess.resolveExecutable(kind.pathExecutable, path: shellPATH) {
      let env = composeEnvironment(for: kind, manifestEnv: [:], shellPATH: shellPATH)
      return HarnessAdapterCommand(
        executable: resolved,
        arguments: kind.pathArguments,
        environment: env
      )
    }
    throw HarnessAdapterError.adapterNotInstalled(kind)
  }

  private func commandForManaged(
    _ verified: HarnessAdapterPersistence.VerifiedManagedAdapter,
    kind: HarnessAgentKind,
    shellPATH: String
  ) throws -> HarnessAdapterCommand {
    switch verified.manifest.distribution {
    case .binary(let bin):
      let env = composeEnvironment(for: kind, manifestEnv: bin.env, shellPATH: shellPATH)
      return HarnessAdapterCommand(
        executable: verified.realTargetPath,
        arguments: bin.args,
        environment: env
      )
    case .npx(let npx):
      let env = composeEnvironment(for: kind, manifestEnv: npx.env, shellPATH: shellPATH)
      switch npx.runtime {
      case .direct:
        return HarnessAdapterCommand(
          executable: verified.realTargetPath,
          arguments: npx.args,
          environment: env
        )
      case .node:
        guard let nodePath = HarnessProcess.resolveExecutable("node", path: shellPATH) else {
          throw HarnessAdapterError.missingNodeRuntime(kind)
        }
        return HarnessAdapterCommand(
          executable: nodePath,
          arguments: [verified.realTargetPath] + npx.args,
          environment: env
        )
      }
    }
  }

  private func lookupManaged(for kind: HarnessAgentKind) -> HarnessAdapterPersistence.ManagedLookup
  {
    guard
      let root = HarnessAdapterPersistence.resolveRootLocation(
        customProvider: customAdaptersFolder)
    else {
      return .notInstalled
    }
    return HarnessAdapterPersistence.loadManagedAdapter(for: kind, in: root)
  }

  private func composeEnvironment(
    for kind: HarnessAgentKind,
    manifestEnv: [String: String],
    shellPATH: String
  ) -> [String: String] {
    var env = HarnessProcess.sanitizedEnvironment(from: baseEnvironment)
    for (key, value) in manifestEnv {
      env[key] = value
    }
    env["PATH"] = shellPATH
    for (key, value) in kind.requiredAdapterEnvironment {
      env[key] = value
    }
    return env
  }

  private func evaluateActiveSource(
    kind: HarnessAgentKind,
    customRaw: String?,
    managedLookup: HarnessAdapterPersistence.ManagedLookup,
    detectedPath: String?,
    nodeAvailable: Bool
  ) -> (source: HarnessAdapterSource?, error: HarnessAdapterError?) {
    if let customRaw {
      switch AgentLaunchCommand.normalizeAndCheckSyntax(customRaw) {
      case .success(let normalized):
        return (.custom(command: normalized), nil)
      case .failure(let error):
        return (nil, .invalidCustomCommand(kind, String(describing: error)))
      }
    }
    switch managedLookup {
    case .installed(let verified):
      if case .npx(let npx) = verified.manifest.distribution, npx.runtime == .node, !nodeAvailable {
        return (nil, .missingNodeRuntime(kind))
      }
      return (.managed(verified.manifest), nil)
    case .corrupt(let error):
      return (nil, error)
    case .notInstalled:
      if let detectedPath {
        return (.shellPATH(executable: detectedPath, arguments: kind.pathArguments), nil)
      }
      return (nil, .adapterNotInstalled(kind))
    }
  }
}
