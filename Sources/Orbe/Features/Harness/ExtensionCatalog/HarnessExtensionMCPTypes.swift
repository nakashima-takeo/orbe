import Foundation

enum HarnessExtensionMCPTransport: Equatable, Sendable {
  case stdio(
    command: HarnessExtensionCommand, args: [String], env: [HarnessACPMCPServer.EnvEntry])
  case http(url: String, headers: [HarnessACPMCPServer.HTTPHeader])
}

struct HarnessMCPServerIdentity: Hashable, Sendable {
  let source: HarnessExtensionSource
  let plugin: String?
  let name: String
}

typealias HarnessMCPConnectionNames = [HarnessMCPServerIdentity: String]

struct HarnessExtensionMCPServer: Equatable, Sendable {
  let name: String
  let source: HarnessExtensionSource
  let plugin: String?
  let pluginRootPath: String
  let transport: HarnessExtensionMCPTransport?
  let validity: HarnessExtensionValidity
  let diagnostics: [HarnessExtensionDiagnostic]

  var identity: HarnessMCPServerIdentity {
    HarnessMCPServerIdentity(source: source, plugin: plugin, name: name)
  }
}

struct HarnessExtensionMCPServerEntry: Equatable, Sendable {
  let server: HarnessExtensionMCPServer
  let isActive: Bool
  let overrideStatus: HarnessExtensionOverrideStatus
  let connectedName: String?
}

struct HarnessExtensionRuntimeMCPServer: Equatable, Sendable {
  let name: String
  let definedName: String
  let pluginRootPath: String
  let transport: HarnessExtensionMCPTransport
}
