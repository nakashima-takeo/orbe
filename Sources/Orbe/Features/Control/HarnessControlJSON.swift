import Foundation
import OrbeSessionLog

enum HarnessControlJSON {

  static func diagnostic(_ diagnostic: HarnessExtensionDiagnostic) -> [String: Any] {
    var json: [String: Any] = [
      "severity": diagnostic.severity.rawValue, "code": diagnostic.code.wireCode,
      "message": diagnostic.message,
    ]
    json["line"] = diagnostic.line
    return json
  }

  static func layerDiagnostic(_ diagnostic: HarnessExtensionLayerDiagnostic) -> [String: Any] {
    var json: [String: Any] = [
      "source": diagnostic.source.rawValue, "section": diagnostic.section.rawValue,
      "path": diagnostic.path, "diagnostic": Self.diagnostic(diagnostic.diagnostic),
    ]
    json["plugin"] = diagnostic.plugin
    return json
  }

  static func mcpCollision(_ collision: HarnessExtensionMCPCollision) -> [String: Any] {
    [
      "serverName": collision.serverName,
      "sources": collision.sources.map { source -> [String: Any] in
        var json: [String: Any] = ["source": source.source.rawValue]
        json["plugin"] = source.plugin
        return json
      },
      "diagnostic": diagnostic(collision.diagnostic),
    ]
  }

  static func plugin(
    _ entry: HarnessExtensionPluginEntry, enablement: HarnessResolvedPluginEnablement
  ) -> [String: Any] {
    let plugin = entry.plugin
    let package = plugin.package
    let element = Element(isActive: entry.isActive, overrideStatus: entry.overrideStatus)
    var json: [String: Any] = [
      "name": plugin.name, "source": plugin.source.rawValue, "rootPath": plugin.resolvedRootPath,
      "validity": plugin.validity.rawValue, "active": entry.isActive,
      "overrideStatus": entry.overrideStatus.wireName,
      "skills": (package?.skills ?? []).map { skill($0, element) },
      "roles": (package?.roles ?? []).map { role($0, element) },
      "mcpServers": entry.mcpServers.map(mcpServer),
      "hooks": (package?.hooks ?? []).map {
        hook($0, isActive: entry.isActive && $0.validity == .valid)
      },
      "incomplete": package.map(sectionIncomplete) ?? sectionIncomplete(nil),
      "diagnostics": plugin.diagnostics.map(diagnostic),
      "sectionDiagnostics": (package?.diagnostics ?? []).map(layerDiagnostic),
    ]
    json.merge(enablementJSON(enablement)) { _, new in new }
    json["manifest"] = plugin.manifest.map(manifest)
    return json
  }

  static func enablementJSON(_ enablement: HarnessResolvedPluginEnablement) -> [String: Any] {
    [
      "enabled": enablement.isEnabled, "globalEnabled": enablement.isGloballyEnabled,
      "workspaceOverride": enablement.workspaceOverride.map { $0 as Any } ?? NSNull(),
    ]
  }

  private static func manifest(_ manifest: HarnessPluginManifest) -> [String: Any] {
    var json: [String: Any] = ["keywords": manifest.keywords]
    json["schema"] = manifest.schema
    json["name"] = manifest.name
    json["displayName"] = manifest.displayName
    json["version"] = manifest.version
    json["description"] = manifest.description
    json["homepage"] = manifest.homepage
    json["repository"] = manifest.repository
    json["license"] = manifest.license
    json["privacyPolicyUrl"] = manifest.privacyPolicyUrl
    json["termsOfServiceUrl"] = manifest.termsOfServiceUrl
    json["author"] = manifest.author.map { author -> [String: Any] in
      var json: [String: Any] = [:]
      json["name"] = author.name
      json["email"] = author.email
      json["url"] = author.url
      return json
    }
    return json
  }

  private static func sectionIncomplete(_ package: HarnessExtensionPackage?) -> [String: Any] {
    [
      "skills": package?.skillsIncomplete ?? false, "roles": package?.rolesIncomplete ?? false,
      "mcp": package?.mcpIncomplete ?? false, "hooks": package?.hooksIncomplete ?? false,
    ]
  }

  static func standalone(_ view: HarnessExtensionStandaloneView) -> [String: Any] {
    [
      "source": view.source.rawValue, "rootPath": view.resolvedRootPath,
      "skills": view.skills.map {
        skill($0.skill, Element(isActive: $0.isActive, overrideStatus: $0.overrideStatus))
      },
      "roles": view.roles.map(role),
      "mcpServers": view.mcpServers.map(mcpServer),
      "hooks": view.hooks.map { hook($0.handler, isActive: $0.isActive) },
      "incomplete": [
        "skills": view.skillsIncomplete, "roles": view.rolesIncomplete,
        "mcp": view.mcpIncomplete, "hooks": view.hooksIncomplete,
      ],
      "diagnostics": view.diagnostics.map(layerDiagnostic),
    ]
  }

  struct Element {
    let isActive: Bool
    let overrideStatus: HarnessExtensionOverrideStatus
  }

  private static func skill(_ skill: HarnessExtensionSkill, _ element: Element) -> [String: Any] {
    var json: [String: Any] = [
      "name": skill.name.rawValue, "source": skill.source.rawValue,
      "directoryPath": skill.directoryPath, "validity": skill.validity.rawValue,
      "active": element.isActive && skill.validity == .valid,
      "overrideStatus": element.overrideStatus.wireName,
      "diagnostics": skill.diagnostics.map(diagnostic),
    ]
    json["plugin"] = skill.name.plugin
    json["description"] = skill.description
    return json
  }

  static func role(_ entry: HarnessExtensionRoleEntry) -> [String: Any] {
    role(entry.role, Element(isActive: entry.isActive, overrideStatus: entry.overrideStatus))
  }

  static func role(_ role: HarnessExtensionRole, _ element: Element) -> [String: Any] {
    var json: [String: Any] = [
      "name": role.name.rawValue, "source": role.source.rawValue,
      "hasInstructions": role.instructions != nil, "validity": role.validity.rawValue,
      "active": element.isActive && role.validity == .valid,
      "overrideStatus": element.overrideStatus.wireName,
      "diagnostics": role.diagnostics.map(diagnostic),
    ]
    json["plugin"] = role.name.plugin
    json["description"] = role.description
    json["instructionsFilePath"] = role.instructionsFilePath
    return json
  }

  private static func mcpServer(_ entry: HarnessExtensionMCPServerEntry) -> [String: Any] {
    let server = entry.server
    var json: [String: Any] = [
      "name": server.name, "source": server.source.rawValue,
      "pluginRootPath": server.pluginRootPath, "validity": server.validity.rawValue,
      "active": entry.isActive, "overrideStatus": entry.overrideStatus.wireName,
      "conflicted": entry.isConflicted, "diagnostics": server.diagnostics.map(diagnostic),
    ]
    json["plugin"] = server.plugin
    json["transport"] = server.transport.map(transport)
    return json
  }

  private static func transport(_ transport: HarnessExtensionMCPTransport) -> [String: Any] {
    switch transport {
    case .stdio(let command, let args, let env):
      ["type": "stdio", "command": self.command(command), "args": args, "envKeys": env.map(\.name)]
    case .http(let url, let headers):
      ["type": "http", "url": url, "headerNames": headers.map(\.name)]
    }
  }

  private static func hook(_ handler: HarnessExtensionHookHandler, isActive: Bool) -> [String: Any]
  {
    var json: [String: Any] = [
      "event": handler.event.rawValue, "source": handler.source.rawValue,
      "pluginRootPath": handler.pluginRootPath, "validity": handler.validity.rawValue,
      "active": isActive, "args": handler.args,
      "diagnostics": handler.diagnostics.map(diagnostic),
    ]
    json["plugin"] = handler.plugin
    json["command"] = handler.command.map(command)
    return json
  }

  private static func command(_ command: HarnessExtensionCommand) -> [String: Any] {
    switch command {
    case .packageRelative(let resolvedPath, let raw):
      ["kind": "packageRelative", "value": raw, "resolvedPath": resolvedPath]
    case .absolutePath(let path): ["kind": "absolutePath", "value": path]
    case .bareCommand(let name): ["kind": "bareCommand", "value": name]
    }
  }

  static func candidates(_ chain: [HarnessFallbackCandidate]) -> [[String: Any]] {
    chain.map { ["cli": $0.kind.rawValue, "model": $0.model] }
  }

  static func globalPriority(_ resolved: HarnessResolvedFallbackPriority) -> [String: Any] {
    [
      "effective": candidates(resolved.effective), "source": sourceName(resolved.source),
      "global": candidates(resolved.globalChain),
      "workspaceOverride": resolved.workspaceOverride.map { candidates($0) as Any } ?? NSNull(),
    ]
  }

  static func rolePriority(_ resolved: HarnessResolvedRoleFallbackPriority) -> [String: Any] {
    [
      "effective": candidates(resolved.effectiveChain), "source": sourceName(resolved.source),
      "roleSpecific": resolved.isRoleSpecific, "global": candidates(resolved.globalRoleChain),
      "workspaceOverride": resolved.workspaceRoleOverride.map { candidates($0) as Any }
        ?? NSNull(),
    ]
  }

  private static func sourceName(_ source: HarnessFallbackPrioritySource) -> String {
    switch source {
    case .workspaceOverride: "workspace"
    case .global: "global"
    case .inheritedGlobalFallback: "inheritedGlobal"
    case .unset: "unset"
    }
  }

  static func scope(_ scope: HarnessRepositoryScope) -> [String: Any] {
    ["kind": scope.kind.rawValue, "path": scope.path]
  }

  static func stillTrustedScope(
    _ scope: HarnessRepositoryScope, basis: HarnessTrustBasis
  ) -> [String: Any] {
    self.scope(scope).merging(trust(basis)) { _, new in new }
  }

  static func trust(_ basis: HarnessTrustBasis) -> [String: Any] {
    switch basis {
    case .workspace: ["trustedBy": "workspace"]
    case .recorded(let record):
      ["trustedBy": "record", "trustedAt": SessionEvent.iso8601(record.trustedAt)]
    }
  }

  static func trustedRepository(_ repository: HarnessTrustedRepository) -> [String: Any] {
    [
      "kind": repository.scope.kind.rawValue, "path": repository.scope.path,
      "trustedAt": SessionEvent.iso8601(repository.trustedAt),
    ]
  }
}
