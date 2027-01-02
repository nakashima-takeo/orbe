import Foundation
import OrbeJobCore

extension HarnessAdapterResolver {
  struct AgyInvocation {
    let executable: HarnessAdapterCommand.AgyExecutable
    let prefix: String?
    let launch: String
  }

  static func agyInvocation(
    _ raw: String, environment: [String: String], workingDirectory: String? = nil
  ) -> AgyInvocation? {
    guard case .success(let simple?) = AgentLaunchCommand.parseSimpleCommand(raw) else {
      return nil
    }
    var assignments = AssignmentState(environment: environment)
    var supportsProbe = workingDirectory == nil
    for assignment in simple.assignments where !assignments.apply(assignment, shell: true) {
      supportsProbe = false
    }
    var prefix = simple.assignments.map(\.raw)
    var words = simple.words[...]
    let usesLauncher = words.first?.probeRole == .launcher
    if usesLauncher {
      prefix.append(words.removeFirst().raw)
    }
    let usesEnv = words.first?.probeRole == .environment
    if usesEnv {
      guard
        let env = words.removeFirst().environmentLauncher(
          in: assignments.searchDirectories, cwd: workingDirectory)
      else { return nil }
      prefix.append(env)
      while let word = words.first, word.assignmentKey != nil {
        if !assignments.apply(word, shell: false) {
          supportsProbe = false
        }
        prefix.append(words.removeFirst().raw)
      }
    }
    guard let command = words.first,
      command.probeRole == .executable || command.relativePath != nil,
      !(usesLauncher || usesEnv) || command.parts.first != .literal("-"),
      !usesEnv || !command.parts.contains(.literal("=")),
      let executable = command.resolvedExecutable(
        in: assignments.searchDirectories, home: environment["HOME"], cwd: workingDirectory)
    else { return nil }
    guard supportsProbe, command.probeRole == .executable,
      !executable.isSystemCommand,
      !usesEnv || !executable.launchPath.contains("="),
      words.dropFirst().first?.staticValue == "acp", acceptsACPArguments(words.dropFirst(2))
    else { return AgyInvocation(executable: executable, prefix: nil, launch: raw) }
    let word =
      command.staticValue?.contains("/") == false
      ? ShellWord.quoted(executable.launchPath) : command.raw
    prefix.append(word)
    return AgyInvocation(
      executable: executable,
      prefix: prefix.joined(separator: " "),
      launch: (prefix + words.dropFirst().map(\.raw)).joined(separator: " "))
  }

  private static let agyPathValueOptions: Set<String> = [
    "-log-file", "--log-file",
    "-add-dir", "--add-dir",
    "-cli_log_file", "--cli_log_file",
    "-cli-log-file", "--cli-log-file",
  ]

  private static func acceptsACPArguments(_ arguments: ArraySlice<AgentLaunchCommand.WordToken>)
    -> Bool
  {
    var acceptsPath = false
    for argument in arguments {
      if !(acceptsPath && argument.isFixedHomePath), argument.maySelectAgyDataFolder {
        return false
      }
      acceptsPath = argument.staticValue.map(Self.agyPathValueOptions.contains) ?? false
    }
    return true
  }
}

private extension AgentLaunchCommand.WordToken {
  enum ProbeRole {
    case launcher
    case environment
    case executable
  }

  var probeRole: ProbeRole? {
    guard !isAssignment else { return nil }
    let slash = parts.lastIndex(of: .literal("/"))
    let path = absolutePath
    guard slash == nil || path != nil,
      let name = Self.literalValue(parts[(slash.map { $0 + 1 } ?? 0)...]), !name.isEmpty,
      slash != nil || !isPlain || !AgentLaunchCommand.isShellReservedWord(name)
    else { return nil }
    let command = name.lowercased()
    switch command {
    case "exec", "command": return slash == nil && name == command ? .launcher : nil
    case "env": return slash == nil || path == ["usr", "bin", "env"] ? .environment : nil
    case "eval", ".", "source", "builtin", "trap", "fc", "let", "time", "coproc",
      "nice", "nohup", "sudo", "su", "doas", "xargs", "arch", "caffeinate", "timeout",
      "gtimeout", "stdbuf", "script", "sandbox-exec", "setsid", "xcrun", "taskpolicy", "osascript",
      "sh", "bash", "zsh", "dash", "ksh", "csh", "tcsh", "fish",
      "node", "npx", "uvx", "bunx", "pnx", "pnpx", "python", "python3", "ruby", "perl":
      return nil
    default:
      let isSystemCommand = HarnessAdapterCommand.AgyExecutable.systemFolders.contains {
        path?.starts(with: $0) == true
      }
      return isSystemCommand ? nil : .executable
    }
  }

  private func searchedPath(in directories: [String], cwd: String?) -> String? {
    guard let name = staticValue else { return nil }
    var resolved: [String] = []
    for part in directories {
      if part.hasPrefix("/") {
        resolved.append(part)
      } else if let cwd {
        resolved.append(cwd + "/" + part)
      } else {
        return nil
      }
    }
    return ShellPATH.executable(named: name, inDirectories: resolved)
  }

  func environmentLauncher(in directories: [String]?, cwd: String?) -> String? {
    let candidate =
      parts.contains(.literal("/"))
      ? staticValue
      : directories.flatMap { searchedPath(in: $0, cwd: cwd) }
    guard let candidate,
      HarnessAdapterPathValidator.canonicalRealPathWithErrno(candidate).path == "/usr/bin/env"
    else { return nil }
    return "/usr/bin/env"
  }

  func resolvedExecutable(in directories: [String]?, home: String?, cwd: String?)
    -> HarnessAdapterCommand.AgyExecutable?
  {
    if parts.contains(.literal("/")) {
      if let literal = staticValue ?? relativePath {
        if !literal.hasPrefix("/"), let cwd { return .init(cwd + "/" + literal) }
        return .init(literal)
      }
      guard isFixedHomePath, let home, home.hasPrefix("/"),
        let suffix = Self.literalValue(parts.dropFirst())
      else { return nil }
      return .init(home + suffix)
    }
    guard let directories, let found = searchedPath(in: directories, cwd: cwd) else { return nil }
    let executable = HarnessAdapterCommand.AgyExecutable(found)
    return executable.realPath == nil ? nil : executable
  }

  var relativePath: String? {
    if let path = staticValue, path.contains("/"), !path.hasPrefix("/") { return path }
    guard parts.first == .variable("PWD", quoted: true), parts.dropFirst().first == .literal("/"),
      let suffix = Self.literalValue(parts.dropFirst())
    else { return nil }
    return "." + suffix
  }

  var isFixedHomePath: Bool {
    (parts.first == .home || parts.first == .variable("HOME", quoted: true))
      && parts.dropFirst().first == .literal("/") && Self.literalValue(parts.dropFirst()) != nil
  }

  private var absolutePath: [String]? {
    var components: [String]
    switch parts.first {
    case .literal("/"): components = []
    case .home: components = ["~"]
    case .variable("HOME", _) where parts.dropFirst().first == .literal("/"): components = ["~"]
    default: return nil
    }
    let base = components
    guard let path = Self.literalValue(parts.dropFirst()) else { return nil }
    for component in path.split(separator: "/") {
      switch component {
      case ".": break
      case "..": _ = components.popLast()
      default: components.append(component.lowercased())
      }
    }
    return components.starts(with: base) ? components : nil
  }

  private static let agyDataFolderOptions: Set<String> = [
    "gemini-dir", "gemini_dir", "app-data-dir", "app_data_dir",
    "cli_dir_name", "cli-dir-name",
    "cloud_code_endpoint", "cloud-code-endpoint",
    "use_stubby_auth", "use-stubby-auth",
    "is_google3_workspace", "is-google3-workspace",
    "is_google_internal", "is-google-internal",
  ]

  var maySelectAgyDataFolder: Bool {
    for part in parts {
      switch part {
      case .dynamic, .variable(_, quoted: false): return true
      case .literal, .home, .variable: break
      }
    }
    if case .literal(let first) = parts.first, first != "-" { return false }
    let end = parts.firstIndex(of: .literal("=")) ?? parts.endIndex
    guard let option = Self.literalValue(parts[..<end]) else { return true }
    return Self.agyDataFolderOptions.contains(String(option.drop { $0 == "-" }))
  }

  var assignmentKey: String? {
    guard let equals = parts.firstIndex(of: .literal("=")), equals > 0,
      parts.first != .literal("-")
    else { return nil }
    return Self.literalValue(parts[..<equals])
  }

  private static let runtimeVariables: Set<String> = [
    "BASH", "BASHPID", "DIRSTACK", "PWD", "OLDPWD", "LINENO", "RANDOM", "SECONDS", "SHLVL",
    "PPID", "FUNCNAME", "PIPESTATUS", "REPLY", "OPTIND", "OPTARG", "OPTERR", "_",
    "EPOCHSECONDS", "EPOCHREALTIME", "SRANDOM",
  ]

  func hasStableExpansions(shell: Bool) -> Bool {
    parts.allSatisfy { part in
      switch part {
      case .literal, .home: true
      case .variable(let name, let quoted):
        (shell || quoted) && !name.hasPrefix("BASH_") && !Self.runtimeVariables.contains(name)
          && JobEnvironmentName(rawValue: name) == nil
      case .dynamic: false
      }
    }
  }
}

private struct AssignmentState {
  private let initialPath: [String]
  private var initialPathAvailable = true
  private var initialHomeAbsolute: Bool
  var searchDirectories: [String]?

  init(environment: [String: String]) {
    let directories = (environment["PATH"] ?? "")
      .split(separator: ":", omittingEmptySubsequences: false)
      .map(String.init)
    initialPath = directories
    searchDirectories = directories
    initialHomeAbsolute = environment["HOME"]?.hasPrefix("/") == true
  }

  mutating func apply(_ token: AgentLaunchCommand.WordToken, shell: Bool) -> Bool {
    guard let key = token.assignmentKey,
      let equals = token.parts.firstIndex(of: .literal("="))
    else {
      searchDirectories = nil
      return false
    }
    let canUseInitialPath = initialPathAvailable
    if key == "PATH" || (shell && key == "PATH+") {
      searchDirectories = nil
      initialPathAvailable = false
    }
    let canUseInitialHome = initialHomeAbsolute
    if key == "HOME" || (shell && key == "HOME+") {
      initialHomeAbsolute = false
    }
    guard token.hasStableExpansions(shell: shell), !(shell && key.hasSuffix("+")) else {
      return false
    }
    let value = token.parts[(equals + 1)...]
    if key == "HOME" {
      return value.first == .literal("/")
        || (canUseInitialHome && value.first == .variable("HOME", quoted: true)
          && AgentLaunchCommand.WordToken.literalValue(value.dropFirst()) != nil)
    }
    guard key == "PATH" else { return true }
    let entries = value.split(
      separator: .literal(":"), omittingEmptySubsequences: false)
    var directories: [String] = []
    for entry in entries {
      if entry.count == 1, case .variable("PATH", _)? = entry.first {
        guard canUseInitialPath else { return false }
        directories.append(contentsOf: initialPath)
      } else {
        guard let directory = AgentLaunchCommand.WordToken.literalValue(entry) else {
          return false
        }
        directories.append(directory)
      }
    }
    searchDirectories = directories
    return directories.allSatisfy { $0.hasPrefix("/") }
  }
}

private extension HarnessAdapterCommand.AgyExecutable {
  static let systemFolders = [["bin"], ["sbin"], ["usr", "bin"], ["usr", "sbin"]]

  var isSystemCommand: Bool {
    guard let realPath else { return false }
    let components = realPath.lowercased().split(separator: "/").map(String.init)
    return Self.systemFolders.contains { components.starts(with: $0) }
  }
}
