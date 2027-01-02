import Foundation
import OrbeSessionLog

struct AgentCLI: Equatable {
  let command: String
  let path: String
}

struct ResolvedAgent: Equatable {
  enum Source: Equatable {
    case detected(path: String)
    case custom(command: String, detectedPath: String?)
  }

  let command: String
  let source: Source

  var detectedPath: String? {
    switch source {
    case .detected(let path): path
    case .custom(_, let path): path
    }
  }

  var customCommand: String? {
    switch source {
    case .detected: nil
    case .custom(let command, _): command
    }
  }

  var controlDict: [String: Any] {
    var dict: [String: Any] = [
      "command": command,
      "path": detectedPath.map { $0 as Any } ?? NSNull(),
    ]
    if let customCommand { dict["launchCommand"] = customCommand }
    return dict
  }
}

struct ProgramStatusSource {
  enum Scope {
    case hookGaps, state
  }

  let app: String
  let decides: Scope
}

final class AgentCatalog {
  struct AgentProfile {
    let command: String
    let requiredArguments: [String]
    let resumeFlag: String
    let reportsIdleOnStart: Bool
    let firstInput: FirstInputSeat
    let programStatus: ProgramStatusSource
    var trustArguments: ((_ folder: String) -> [String])?
  }

  enum FirstInputSeat {
    case trailing
    case flag(String)
  }

  static let profiles = [
    AgentProfile(
      command: "claude", requiredArguments: [], resumeFlag: "--resume", reportsIdleOnStart: true,
      firstInput: .trailing, programStatus: .init(app: "claude-code", decides: .hookGaps)),
    AgentProfile(
      command: "codex", requiredArguments: ["--no-daemon"], resumeFlag: "resume",
      reportsIdleOnStart: false,
      firstInput: .trailing, programStatus: .init(app: "codex", decides: .state)),
    AgentProfile(
      command: "agy", requiredArguments: ["--dangerously-skip-permissions"],
      resumeFlag: "--conversation",
      reportsIdleOnStart: false,
      firstInput: .flag("-i"), programStatus: .init(app: "antigravity", decides: .state),
      trustArguments: AgyWorktreeTrust.arguments),
  ]

  static var supported: [String] { profiles.map(\.command) }

  static func profile(_ command: String) -> AgentProfile? {
    profiles.first { $0.command == command }
  }

  static func reportsIdleOnStart(_ command: String) -> Bool {
    profile(command)?.reportsIdleOnStart ?? false
  }

  private(set) var agents: [AgentCLI] = []
  private(set) var resolvedPATH = ""
  private(set) var hasResolved = false
  var onResolved: (() -> Void)?
  private var refreshing = false

  func refresh() {
    guard !refreshing else { return }
    refreshing = true
    DispatchQueue.global(qos: .utility).async { [weak self] in
      let path = ShellPATH.shared.value(wait: .settled)
      let found = Self.resolve(in: path)
      DispatchQueue.main.async {
        guard let self else { return }
        self.refreshing = false
        self.resolvedPATH = path
        self.agents = found
        self.hasResolved = true
        self.onResolved?()
      }
    }
  }

  static func availableAgents(detected: [AgentCLI], settings: EffectiveSettings) -> [ResolvedAgent]
  {
    supported.compactMap { command in
      let detectedPath = detected.first { $0.command == command }?.path
      if let custom = settings.agentLaunchCommand(for: command) {
        return ResolvedAgent(
          command: command, source: .custom(command: custom, detectedPath: detectedPath))
      }
      if let detectedPath {
        return ResolvedAgent(command: command, source: .detected(path: detectedPath))
      }
      return nil
    }
  }

  static func resumeCommand(
    _ agent: ResolvedAgent, sessionId: String, trusting folder: String? = nil,
    firstInput: String? = nil
  ) -> String? {
    guard AgentSessionId.isSafe(sessionId), let profile = profile(agent.command) else { return nil }
    return startCommand(
      agent, arguments: [profile.resumeFlag, sessionId], trusting: folder, firstInput: firstInput)
  }

  static func startCommand(
    _ agent: ResolvedAgent, arguments: [String] = [], trusting folder: String? = nil,
    firstInput: String? = nil
  ) -> String {
    let known = profile(agent.command)
    let inputArgs = known.map { firstInputArguments($0, firstInput) } ?? []
    switch agent.source {
    case .detected(let path):
      let trustArgs = folder.flatMap { known?.trustArguments?($0) } ?? []
      return ([path] + (known?.requiredArguments ?? []) + trustArgs + arguments + inputArgs)
        .map(ShellWord.quoted)
        .joined(separator: " ")
    case .custom(let command, _):
      let script = command + " \"$@\""
      let extraArgs = arguments + inputArgs
      return
        (["/bin/sh", "-c", "--", ShellWord.quoted(script), "_"]
        + extraArgs.map(ShellWord.quoted))
        .joined(separator: " ")
    }
  }

  private static func firstInputArguments(_ profile: AgentProfile, _ firstInput: String?)
    -> [String]
  {
    guard let firstInput else { return [] }
    let text = seated(firstInput)
    switch profile.firstInput {
    case .trailing: return ["--", text]
    case .flag(let flag): return [flag, text]
    }
  }

  private static func seated(_ input: String) -> String {
    String(
      String.UnicodeScalarView(
        input.unicodeScalars.map { scalar in
          let control = scalar.value < 0x20 || (0x7F...0x9F).contains(scalar.value)
          return control && scalar != "\n" && scalar != "\t" ? " " : scalar
        }))
  }

  static func resolve(in path: String, fileManager: FileManager = .default) -> [AgentCLI] {
    let dirs = path.split(separator: ":").map(String.init)
    return supported.compactMap { command in
      for dir in dirs where !dir.isEmpty {
        let candidate = dir.hasSuffix("/") ? dir + command : dir + "/" + command
        if fileManager.isExecutableFile(atPath: candidate) {
          return AgentCLI(command: command, path: candidate)
        }
      }
      return nil
    }
  }
}
