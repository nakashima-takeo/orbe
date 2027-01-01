import Foundation

struct HarnessAdapterResolver: Sendable {
  private let customAdaptersFolder: (@Sendable () -> URL?)?
  let pathProvider: @Sendable () -> String
  private let baseEnvironment: [String: String]?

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
    try resolveCommand(
      for: kind, customCommand: settings[SettingKeys.harnessAdapterCommand(for: kind)],
      path: pathProvider())
  }

  static func resolveFirstAvailableKind(
    from statuses: [HarnessAgentKind: HarnessAdapterStatus]
  ) -> HarnessAgentKind? {
    HarnessAgentKind.allCases.first { statuses[$0]?.isAvailable == true }
  }

  static func representativeError(
    from statuses: [HarnessAgentKind: HarnessAdapterStatus]
  ) -> HarnessAdapterError {
    HarnessAgentKind.allCases.lazy
      .compactMap { statuses[$0]?.resolutionError }
      .first { !$0.isMissingAdapter } ?? .noAdapterInstalled
  }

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

    var resolution =
      customRaw.map { customResolution(kind: kind, command: $0, path: shellPATH) }
      ?? evaluateResolution(
        kind: kind, managedLookup: lookup, detectedPath: detectedPath,
        nodeAvailable: toolchain.node != nil)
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

  func resolveCommand(
    for kind: HarnessAgentKind,
    customCommand: String?,
    path: String
  ) throws(HarnessAdapterError) -> HarnessAdapterCommand {
    if let customCommand {
      switch AgentLaunchCommand.normalizeAndCheckSyntax(customCommand) {
      case .failure(let error):
        throw .invalidCustomCommand(kind, String(describing: error))
      case .success(let normalized):
        func shellArguments(_ prefix: String) -> [String] {
          ["-c", "--", prefix + " \"$@\"", "_"]
        }
        let environment = composeEnvironment(for: kind, manifestEnv: [:], shellPATH: path)
        let invocation =
          kind == .agy ? Self.agyInvocation(normalized, environment: environment) : nil
        return HarnessAdapterCommand(
          executable: "/bin/sh", arguments: shellArguments(invocation?.launch ?? normalized),
          environment: environment, resolvesExecutableByPATH: invocation?.prefix == nil,
          customAdapterCommand: customCommand,
          agyLaunch: kind == .agy
            ? .init(
              executable: invocation?.executable,
              probePrefix: invocation?.prefix.map(shellArguments)) : nil)
      }
    }
    switch lookupManaged(for: kind) {
    case .notInstalled:
      guard let resolved = HarnessProcess.resolveExecutable(kind.pathExecutable, path: path) else {
        throw .adapterNotInstalled(kind)
      }
      return installedCommand(
        kind, executable: resolved, arguments: kind.pathArguments,
        environment: composeEnvironment(for: kind, manifestEnv: [:], shellPATH: path))
    case .corrupt(let error):
      throw error
    case .installed(let verified):
      return try resolveManaged(verified, kind: kind, path: path)
    }
  }

  private func installedCommand(
    _ kind: HarnessAgentKind, executable: String, arguments: [String],
    environment: [String: String], entryPoint: String? = nil
  ) -> HarnessAdapterCommand {
    let prefix = entryPoint.map { [$0] } ?? []
    return HarnessAdapterCommand(
      executable: executable, arguments: prefix + arguments, environment: environment,
      resolvesExecutableByPATH: false,
      agyLaunch: kind == .agy
        ? .init(executable: .init(executable), probePrefix: prefix) : nil)
  }

  private func resolveManaged(
    _ verified: HarnessAdapterPersistence.VerifiedManagedAdapter,
    kind: HarnessAgentKind, path: String
  ) throws(HarnessAdapterError) -> HarnessAdapterCommand {
    let target = verified.realTargetPath
    func environment(_ manifestEnv: [String: String]) -> [String: String] {
      composeEnvironment(
        for: kind, manifestEnv: manifestEnv.merging(kind.managedAdapterEnvironment) { $1 },
        shellPATH: path)
    }
    switch verified.manifest.distribution {
    case .binary(let bin):
      return installedCommand(
        kind, executable: target, arguments: bin.args, environment: environment(bin.env))
    case .npx(let npx):
      let env = environment(npx.env)
      switch npx.runtime {
      case .direct:
        return installedCommand(kind, executable: target, arguments: npx.args, environment: env)
      case .node:
        guard let node = HarnessProcess.resolveExecutable("node", path: path) else {
          throw .missingNodeRuntime(kind)
        }
        return installedCommand(
          kind, executable: node, arguments: npx.args, environment: env, entryPoint: target)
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
    OrbeRuntimeEnv.injectConnection(into: &env)
    return env
  }

  private func customResolution(kind: HarnessAgentKind, command: String, path: String)
    -> HarnessAdapterResolution
  {
    switch AgentLaunchCommand.normalizeAndCheckSyntax(command) {
    case .success(let normalized):
      let answers =
        kind != .agy
        || Self.agyInvocation(
          normalized,
          environment: composeEnvironment(for: kind, manifestEnv: [:], shellPATH: path))?.prefix
          != nil
      return .launchable(.custom(command: normalized, answersModelProbe: answers))
    case .failure(let error):
      return .failed(.invalidCustomCommand(kind, String(describing: error)))
    }
  }

  private func evaluateResolution(
    kind: HarnessAgentKind,
    managedLookup: HarnessAdapterPersistence.ManagedLookup,
    detectedPath: String?,
    nodeAvailable: Bool
  ) -> HarnessAdapterResolution {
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

enum AgySubcommandResolution: Equatable, Sendable {
  case command(HarnessAdapterCommand)
  case unsupportedCustomCommand(HarnessAdapterCommand)
  case failed(HarnessAdapterError)
}

extension HarnessAdapterResolver {
  func resolveAgyModels(customCommand: String?, path shellPATH: String) -> AgySubcommandResolution {
    do throws(HarnessAdapterError) {
      return try resolveCommand(for: .agy, customCommand: customCommand, path: shellPATH).agyModels
    } catch {
      return .failed(error)
    }
  }
}
