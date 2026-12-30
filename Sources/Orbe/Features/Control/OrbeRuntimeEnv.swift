import Foundation
import OrbeJobCore
import OrbeTerminalWire

enum OrbeRuntimeEnv {
  enum Marker: String, CaseIterable {
    case tab = "ORBE_TAB"
    case bundleId = "ORBE_BUNDLE_ID"
    case reportBin = "ORBE_REPORT_BIN"
    case mcpBin = "ORBE_MCP_BIN"
    case sock = "ORBE_SOCK"
  }

  static var markerNames: [String] {
    Marker.allCases.map(\.rawValue) + [AgentHookReport.shellIdVariable]
  }

  static let inheritedSessionMarkers = [
    "CLAUDECODE",
    "CLAUDE_CODE_CHILD_SESSION",
    "CLAUDE_CODE_SESSION_ID",
    "CLAUDE_CODE_ENTRYPOINT",
    "CLAUDE_EFFORT",
    "AI_AGENT",
  ]

  static var namesRemovedAtLaunch: [String] {
    inheritedSessionMarkers + markerNames + JobEnvironmentName.allCases.map(\.rawValue)
  }

  static let shellFeaturesName = "GHOSTTY_SHELL_FEATURES"

  static func removingGUIDirectories(from path: String) -> String {
    path.split(separator: ":", omittingEmptySubsequences: false)
      .filter { !isGUIDirectory(String($0)) }
      .joined(separator: ":")
  }

  private static func isGUIDirectory(_ path: String) -> Bool {
    let directory = URL(fileURLWithPath: path)
    let tail = directory.pathComponents.suffix(3)
    guard tail.count == 3, tail.first?.hasSuffix(".app") == true,
      tail.dropFirst().elementsEqual(["Contents", "MacOS"])
    else { return false }
    return FileManager.default.isExecutableFile(
      atPath: directory.appendingPathComponent("Orbe").path)
  }

  static var reportBinaryPath: String? { bundledExecutable("orbe-report") }

  static var mcpBinaryPath: String? { bundledExecutable("orbe-mcp") }

  private static func bundledExecutable(_ name: String) -> String? {
    guard let resources = BundledResources.root else { return nil }
    let path = resources.appendingPathComponent("bin/\(name)").path
    return FileManager.default.isExecutableFile(atPath: path) ? path : nil
  }

  static var bundledBinDir: String? {
    guard let resources = BundledResources.root else { return nil }
    let path = resources.appendingPathComponent("bin").path
    var isDir: ObjCBool = false
    guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue else {
      return nil
    }
    return path
  }

  static func prependBundledBin(to env: inout [String: String]) {
    guard let binDir = bundledBinDir else { return }
    let base = env["PATH"] ?? ProcessInfo.processInfo.environment["PATH"] ?? ""
    env["PATH"] = base.isEmpty ? binDir : "\(binDir):\(base)"
  }

  static func inject(into env: inout [String: String], tabId: Int) {
    let sock = controlSocketPath
    injectConnection(into: &env, sock: sock)
    env[Marker.tab.rawValue] = String(tabId)
    env[Marker.bundleId.rawValue] = StateDir.channelBundleId
    env[Marker.reportBin.rawValue] = reportBinaryPath
    env[Marker.mcpBin.rawValue] = sock == nil ? nil : mcpBinaryPath
  }

  static func injectConnection(into env: inout [String: String]) {
    injectConnection(into: &env, sock: controlSocketPath)
  }

  private static func injectConnection(into env: inout [String: String], sock: String?) {
    prependBundledBin(to: &env)
    env[Marker.sock.rawValue] = sock
  }

  static var controlSocketPath: String? {
    let sock = ControlServer.shared.socketPath
    return sock.isEmpty ? nil : sock
  }
}
