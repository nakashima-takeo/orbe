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

  /// 取得済みのアダプタ診断から `claude > codex > agy` 順で利用できる最初の CLI を返す（I/O なし）。
  static func resolveFirstAvailableKind(
    from statuses: [HarnessAgentKind: HarnessAdapterStatus]
  ) -> HarnessAgentKind? {
    HarnessAgentKind.allCases.first { statuses[$0]?.isAvailable == true }
  }

  /// 利用できる CLI が無いときの代表エラー。未導入より設定エラー（管理導入物破損・`node` 欠落など）を優先し、
  /// `claude > codex > agy` 順の最初を返す。設定エラーが無ければ `.noAdapterInstalled`。
  static func representativeError(
    from statuses: [HarnessAgentKind: HarnessAdapterStatus]
  ) -> HarnessAdapterError {
    HarnessAgentKind.allCases.lazy
      .compactMap { statuses[$0]?.resolutionError }
      .first { !$0.isMissingAdapter } ?? .noAdapterInstalled
  }

  /// `installingKinds` は導入の操作が進行中の CLI。
  func inspect(
    for kind: HarnessAgentKind,
    settings: EffectiveSettings,
    installingKinds: Set<HarnessAgentKind>,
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

    var resolution = evaluateResolution(
      kind: kind,
      customRaw: customRaw,
      managedLookup: lookup,
      detectedPath: detectedPath,
      nodeAvailable: toolchain.node != nil
    )
    if resolution == .failed(.adapterNotInstalled(kind)), installingKinds.contains(kind) {
      resolution = .installing
    }

    return HarnessAdapterStatus(
      kind: kind,
      customCommand: customRaw,
      managedState: managedState,
      detectedPath: detectedPath,
      nodeToolchain: toolchain,
      resolution: resolution,
      updateState: updateState
    )
  }

  /// 3 CLI のアダプタを 1 回の `ShellPATH` で診断する。
  func inspectAll(
    settings: EffectiveSettings,
    installingKinds: Set<HarnessAgentKind>,
    path: String? = nil
  ) -> [HarnessAgentKind: HarnessAdapterStatus] {
    let shellPATH = path ?? pathProvider()
    return Dictionary(
      uniqueKeysWithValues: HarnessAgentKind.allCases.map {
        (
          $0,
          inspect(
            for: $0, settings: settings, installingKinds: installingKinds, path: shellPATH)
        )
      })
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

  /// アダプタ（会話用と、モデル候補・プラン使用量の取得用）が受け取る環境。継承したマーカーを外した後に、この Orbe への接続情報を
  /// 入れる（逆順では接続情報も外れる）。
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
    OrbeRuntimeEnv.injectConnection(into: &env)
    return env
  }

  private func evaluateResolution(
    kind: HarnessAgentKind,
    customRaw: String?,
    managedLookup: HarnessAdapterPersistence.ManagedLookup,
    detectedPath: String?,
    nodeAvailable: Bool
  ) -> HarnessAdapterResolution {
    if let customRaw {
      switch AgentLaunchCommand.normalizeAndCheckSyntax(customRaw) {
      case .success(let normalized):
        return .launchable(.custom(command: normalized))
      case .failure(let error):
        return .failed(.invalidCustomCommand(kind, String(describing: error)))
      }
    }
    switch managedLookup {
    case .installed(let verified):
      if case .npx(let npx) = verified.manifest.distribution, npx.runtime == .node, !nodeAvailable {
        return .failed(.missingNodeRuntime(kind))
      }
      return .launchable(.managed(verified.manifest))
    case .corrupt(let error):
      return .failed(error)
    case .notInstalled:
      if let detectedPath {
        return .launchable(.shellPATH(executable: detectedPath, arguments: kind.pathArguments))
      }
      return .failed(.adapterNotInstalled(kind))
    }
  }
}
