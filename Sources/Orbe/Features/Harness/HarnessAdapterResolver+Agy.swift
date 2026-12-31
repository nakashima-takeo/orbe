import Foundation
import OrbeJobCore

extension HarnessAdapterResolver {
  static func agySubcommandPrefix(from rawCustom: String) -> String? {
    guard case .success(let simple?) = AgentLaunchCommand.parseSimpleCommand(rawCustom) else {
      return nil
    }
    return agySubcommandPrefix(from: simple)
  }

  private static func agySubcommandPrefix(from simple: AgentLaunchCommand.SimpleCommand) -> String?
  {
    guard simple.assignments.allSatisfy({ $0.isProbeAssignment(shell: true) }) else { return nil }
    var words = simple.words[...]
    if words.first?.probeRole == .launcher {
      words.removeFirst()
    }
    if words.first?.probeRole == .environment {
      words.removeFirst()
      while let word = words.first, word.parts.contains(.literal("=")) {
        guard word.isProbeAssignment(shell: false) else { return nil }
        words.removeFirst()
      }
    }
    guard let command = words.first, words.dropFirst().first?.staticValue == "acp",
      command.probeRole == .executable,
      words.startIndex == 0 || command.parts.first != .literal("-"),
      !words.dropFirst(2).contains(where: \.maySelectAgyDataFolder)
    else { return nil }
    let prefix = Array(simple.words[...words.startIndex])
    return (simple.assignments + prefix).map(\.raw).joined(separator: " ")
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
      "node", "npx", "uvx", "python", "python3", "ruby", "perl":
      return nil
    default:
      let isSystemCommand = Self.systemFolders.contains { path?.starts(with: $0) == true }
      return isSystemCommand ? nil : .executable
    }
  }

  private static let systemFolders = [["bin"], ["sbin"], ["usr", "bin"], ["usr", "sbin"]]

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

  func isProbeAssignment(shell: Bool) -> Bool {
    guard let equals = parts.firstIndex(of: .literal("=")), equals > 0,
      parts.first != .literal("-"), hasStableExpansions,
      let key = Self.literalValue(parts[..<equals])
    else { return false }
    if shell, key.hasSuffix("+") { return false }
    guard key == "PATH" else { return true }
    let entries = parts[(equals + 1)...].split(
      separator: .literal(":"), omittingEmptySubsequences: false)
    return entries.allSatisfy { entry in
      if entry.count == 1, case .variable("PATH", _)? = entry.first { return true }
      return entry.first == .literal("/")
        && entry.allSatisfy {
          if case .literal = $0 { return true }
          return false
        }
    }
  }

  private static let runtimeVariables: Set<String> = [
    "BASH", "BASHPID", "DIRSTACK", "PWD", "OLDPWD", "LINENO", "RANDOM", "SECONDS", "SHLVL",
    "PPID", "FUNCNAME", "PIPESTATUS", "REPLY", "OPTIND", "OPTARG", "OPTERR", "_",
    "EPOCHSECONDS", "EPOCHREALTIME", "SRANDOM",
  ]

  private var hasStableExpansions: Bool {
    parts.allSatisfy { part in
      switch part {
      case .literal, .home: true
      case .variable(let name, _):
        !name.hasPrefix("BASH_") && !Self.runtimeVariables.contains(name)
          && JobEnvironmentName(rawValue: name) == nil
      case .dynamic: false
      }
    }
  }
}
