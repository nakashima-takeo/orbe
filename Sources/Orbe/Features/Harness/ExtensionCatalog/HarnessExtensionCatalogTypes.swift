import Foundation

enum HarnessExtensionCatalogPolicy: Equatable, Sendable {
  case available(isRepositoryTrusted: Bool, disabledPlugins: Set<String>)
  case unavailable(reason: String)

  var isRepositoryTrusted: Bool {
    if case .available(let trusted, _) = self { return trusted }
    return false
  }

  var disabledPlugins: Set<String> {
    if case .available(_, let disabled) = self { return disabled }
    return []
  }
}

enum HarnessExtensionValidity: String, Equatable, Sendable {
  case valid
  case invalid
}

enum HarnessExtensionOverrideStatus: Equatable, Sendable {
  case none
  case overridesUser
  case overriddenByRepository
  case overrideCandidate
  case protectedFromCandidate

  var wireName: String {
    switch self {
    case .none: "none"
    case .overridesUser: "overridesUser"
    case .overriddenByRepository: "overriddenByRepository"
    case .overrideCandidate: "overrideCandidate"
    case .protectedFromCandidate: "protectedFromCandidate"
    }
  }
}

struct HarnessPluginManifest: Equatable, Sendable {
  struct Author: Equatable, Sendable {
    var name: String?
    var email: String?
    var url: String?
  }

  var schema: String?
  var name: String?
  var displayName: String?
  var version: String?
  var description: String?
  var author: Author?
  var homepage: String?
  var repository: String?
  var license: String?
  var privacyPolicyUrl: String?
  var termsOfServiceUrl: String?
  var keywords: [String] = []
}

struct HarnessExtensionSkill: Equatable, Sendable {
  let name: HarnessIdentifier.QualifiedName
  let source: HarnessRoleSource
  let directoryPath: String
  let description: String?
  let body: String?
  let validity: HarnessExtensionValidity
  let diagnostics: [HarnessExtensionDiagnostic]
}

struct HarnessExtensionRole: Equatable, Sendable {
  let name: HarnessIdentifier.QualifiedName
  let source: HarnessRoleSource
  let description: String?
  let instructions: String?
  let instructionsFilePath: String?
  let validity: HarnessExtensionValidity
  let diagnostics: [HarnessExtensionDiagnostic]
}

struct HarnessExtensionPackage: Equatable, Sendable {
  let source: HarnessRoleSource
  let plugin: String?
  let resolvedRootPath: String
  let skills: [HarnessExtensionSkill]
  let roles: [HarnessExtensionRole]
  let mcpServers: [HarnessExtensionMCPServer]
  let hooks: [HarnessExtensionHookHandler]
  let skillsIncomplete: Bool
  let rolesIncomplete: Bool
  let mcpIncomplete: Bool
  let hooksIncomplete: Bool
  let diagnostics: [HarnessExtensionLayerDiagnostic]

  var incomplete: Bool { skillsIncomplete || rolesIncomplete || mcpIncomplete || hooksIncomplete }

  static func empty(
    source: HarnessRoleSource, path: String, incomplete: Bool
  ) -> HarnessExtensionPackage {
    HarnessExtensionPackage(
      source: source, plugin: nil, resolvedRootPath: path, skills: [], roles: [], mcpServers: [],
      hooks: [], skillsIncomplete: incomplete, rolesIncomplete: incomplete,
      mcpIncomplete: incomplete, hooksIncomplete: incomplete,
      diagnostics: [])
  }
}

struct HarnessExtensionPlugin: Equatable, Sendable {
  let name: String
  let source: HarnessRoleSource
  let resolvedRootPath: String
  let manifest: HarnessPluginManifest?
  let validity: HarnessExtensionValidity
  let diagnostics: [HarnessExtensionDiagnostic]
  let package: HarnessExtensionPackage?
}

struct HarnessExtensionPluginEntry: Equatable, Sendable {
  let plugin: HarnessExtensionPlugin
  let isEnabled: Bool
  let isActive: Bool
  let overrideStatus: HarnessExtensionOverrideStatus
  let mcpServers: [HarnessExtensionMCPServerEntry]
}

struct HarnessExtensionSkillEntry: Equatable, Sendable {
  let skill: HarnessExtensionSkill
  let isActive: Bool
  let overrideStatus: HarnessExtensionOverrideStatus
}

struct HarnessExtensionRoleEntry: Equatable, Sendable {
  let role: HarnessExtensionRole
  let isActive: Bool
  let overrideStatus: HarnessExtensionOverrideStatus
}

struct HarnessExtensionStandaloneView: Equatable, Sendable {
  let source: HarnessRoleSource
  let resolvedRootPath: String
  let skills: [HarnessExtensionSkillEntry]
  let roles: [HarnessExtensionRoleEntry]
  let mcpServers: [HarnessExtensionMCPServerEntry]
  let hooks: [HarnessExtensionHookEntry]
  let skillsIncomplete: Bool
  let rolesIncomplete: Bool
  let mcpIncomplete: Bool
  let hooksIncomplete: Bool
  let diagnostics: [HarnessExtensionLayerDiagnostic]
}

struct HarnessExtensionCatalogView: Equatable, Sendable {
  let repositoryTarget: HarnessRepositoryTarget?
  let policy: HarnessExtensionCatalogPolicy
  let plugins: [HarnessExtensionPluginEntry]
  let userStandalone: HarnessExtensionStandaloneView
  let repositoryStandalone: HarnessExtensionStandaloneView?
  let layerDiagnostics: [HarnessExtensionLayerDiagnostic]
  let mcpCollisions: [HarnessExtensionMCPCollision]
  let userRuntimeIncomplete: Bool
  let repositoryRuntimeIncomplete: Bool
  let userInspectionIncomplete: Bool
  let repositoryInspectionIncomplete: Bool
  let userPluginsListIncomplete: Bool
  let repositoryPluginsListIncomplete: Bool
}
