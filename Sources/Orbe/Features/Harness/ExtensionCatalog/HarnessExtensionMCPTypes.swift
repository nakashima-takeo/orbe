import Foundation

enum HarnessExtensionMCPTransport: Equatable, Sendable {
  case stdio(
    command: HarnessExtensionCommand, args: [String], env: [HarnessACPMCPServer.EnvEntry])
  case http(url: String, headers: [HarnessACPMCPServer.HTTPHeader])
}

struct HarnessExtensionMCPServer: Equatable, Sendable {
  let name: String
  let source: HarnessExtensionSource
  let plugin: String?
  let pluginRootPath: String
  let transport: HarnessExtensionMCPTransport?
  let validity: HarnessExtensionValidity
  let diagnostics: [HarnessExtensionDiagnostic]
}

struct HarnessExtensionMCPServerEntry: Equatable, Sendable {
  let server: HarnessExtensionMCPServer
  let isActive: Bool
  let overrideStatus: HarnessExtensionOverrideStatus
  let isConflicted: Bool
}

struct HarnessExtensionMCPSource: Equatable, Hashable, Sendable {
  let source: HarnessExtensionSource
  let plugin: String?
}

struct HarnessExtensionMCPCollision: Equatable, Sendable {
  let serverName: String
  let sources: [HarnessExtensionMCPSource]
  let diagnostic: HarnessExtensionDiagnostic
}

struct HarnessExtensionRuntimeMCPServer: Equatable, Sendable {
  let name: String
  let origin: HarnessExtensionMCPSource
  let pluginRootPath: String
  let transport: HarnessExtensionMCPTransport
}
