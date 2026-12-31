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
    path shellPATH: String
  ) throws(HarnessAdapterError) -> HarnessAdapterCommand {
    let adapter = try resolveAdapter(for: kind, customCommand: customCommand, path: shellPATH)
    var command = adapter.command
    if kind == .agy, let usage = adapter.agySubcommand(HarnessAgyUsageCommand.arguments) {
      command.agyUsage = .init(customAdapterCommand: customCommand, arguments: usage.arguments)
    }
    return command
  }

  private enum Invocation {
    case shell(String)
    case installed([String], entryPoint: String? = nil)
  }

  private struct ResolvedAdapter {
    let executable: String
    let environment: [String: String]
    let invocation: Invocation

    var command: HarnessAdapterCommand {
      switch invocation {
      case .shell(let text): shellCommand(text)
      case .installed(let arguments, let entryPoint): installedCommand(entryPoint, arguments)
      }
    }

    func agySubcommand(_ arguments: [String]) -> HarnessAdapterCommand? {
      switch invocation {
      case .shell(let text):
        guard let prefix = HarnessAdapterResolver.agySubcommandPrefix(from: text) else {
          return nil
        }
        return shellCommand(prefix, arguments)
      case .installed(_, let entryPoint):
        return installedCommand(entryPoint, arguments)
      }
    }

    private func shellCommand(_ prefix: String, _ arguments: [String] = []) -> HarnessAdapterCommand
    {
      HarnessAdapterCommand(
        executable: executable, arguments: ["-c", "--", prefix + " \"$@\"", "_"] + arguments,
        environment: environment)
    }

    private func installedCommand(
      _ entryPoint: String?, _ arguments: [String]
    ) -> HarnessAdapterCommand {
      HarnessAdapterCommand(
        executable: executable, arguments: (entryPoint.map { [$0] } ?? []) + arguments,
        environment: environment, resolvesExecutableByPATH: false)
    }
  }

  private func resolveAdapter(
    for kind: HarnessAgentKind, customCommand: String?, path: String
  ) throws(HarnessAdapterError) -> ResolvedAdapter {
    if let customCommand {
      switch AgentLaunchCommand.normalizeAndCheckSyntax(customCommand) {
      case .failure(let error):
        throw .invalidCustomCommand(kind, String(describing: error))
      case .success(let normalized):
        return ResolvedAdapter(
          executable: "/bin/sh",
          environment: composeEnvironment(for: kind, manifestEnv: [:], shellPATH: path),
          invocation: .shell(normalized))
      }
    }
    switch lookupManaged(for: kind) {
    case .notInstalled:
      guard let resolved = HarnessProcess.resolveExecutable(kind.pathExecutable, path: path) else {
        throw .adapterNotInstalled(kind)
      }
      return ResolvedAdapter(
        executable: resolved,
        environment: composeEnvironment(for: kind, manifestEnv: [:], shellPATH: path),
        invocation: .installed(kind.pathArguments))
    case .corrupt(let error):
      throw error
    case .installed(let verified):
      return try resolveManaged(verified, kind: kind, path: path)
    }
  }

  private func resolveManaged(
    _ verified: HarnessAdapterPersistence.VerifiedManagedAdapter,
    kind: HarnessAgentKind, path: String
  ) throws(HarnessAdapterError) -> ResolvedAdapter {
    let target = verified.realTargetPath
    func environment(_ manifestEnv: [String: String]) -> [String: String] {
      composeEnvironment(
        for: kind, manifestEnv: manifestEnv.merging(kind.managedAdapterEnvironment) { $1 },
        shellPATH: path)
    }
    switch verified.manifest.distribution {
    case .binary(let bin):
      return ResolvedAdapter(
        executable: target, environment: environment(bin.env), invocation: .installed(bin.args))
    case .npx(let npx):
      let env = environment(npx.env)
      switch npx.runtime {
      case .direct:
        return ResolvedAdapter(
          executable: target, environment: env, invocation: .installed(npx.args))
      case .node:
        guard let node = HarnessProcess.resolveExecutable("node", path: path) else {
          throw .missingNodeRuntime(kind)
        }
        return ResolvedAdapter(
          executable: node, environment: env, invocation: .installed(npx.args, entryPoint: target))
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

enum AgySubcommandResolution: Equatable, Sendable {
  case command(HarnessAdapterCommand)
  case unsupportedCustomCommand
  case failed(HarnessAdapterError)
}

extension HarnessAdapterResolver {
  func resolveAgyModels(customCommand: String?, path shellPATH: String) -> AgySubcommandResolution {
    do throws(HarnessAdapterError) {
      let adapter = try resolveAdapter(for: .agy, customCommand: customCommand, path: shellPATH)
      guard let command = adapter.agySubcommand(["models"]) else {
        return .unsupportedCustomCommand
      }
      return .command(command)
    } catch {
      return .failed(error)
    }
  }
}
