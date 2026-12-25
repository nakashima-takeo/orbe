import Foundation

struct HarnessPluginGroup: Equatable {
  let name: String
  let primary: HarnessExtensionPluginEntry
  let secondary: HarnessExtensionPluginEntry?
  let isRepositoryTrusted: Bool

  enum Severity: Equatable {
    case ok
    case warning
    case error
  }

  static func groups(from view: HarnessExtensionCatalogView) -> [HarnessPluginGroup] {
    let trusted = view.repositoryTarget != nil && view.policy.isRepositoryTrusted
    var order: [String] = []
    var byName: [String: [HarnessExtensionPluginEntry]] = [:]
    for entry in view.plugins {
      if byName[entry.plugin.name] == nil { order.append(entry.plugin.name) }
      byName[entry.plugin.name, default: []].append(entry)
    }
    return order.compactMap { name in
      let entries = byName[name] ?? []
      let repository = entries.first { $0.plugin.source == .repository }
      let user = entries.first { $0.plugin.source == .user }
      let primary: HarnessExtensionPluginEntry?
      let secondary: HarnessExtensionPluginEntry?
      if trusted, let repository {
        (primary, secondary) = (repository, user)
      } else if let user {
        (primary, secondary) = (user, repository)
      } else {
        (primary, secondary) = (repository, nil)
      }
      return primary.map {
        HarnessPluginGroup(
          name: name, primary: $0, secondary: secondary, isRepositoryTrusted: trusted)
      }
    }
  }

  var manifest: HarnessPluginManifest? { primary.plugin.manifest }
  var package: HarnessExtensionPackage? { primary.plugin.package }
  var isEnabled: Bool { primary.isEnabled }
  var isInvalid: Bool { primary.plugin.validity == .invalid }

  var replacesUser: Bool {
    isRepositoryTrusted && primary.plugin.source == .repository
      && secondary?.plugin.source == .user
  }

  var hasUntrustedRepository: Bool {
    !isRepositoryTrusted
      && (primary.plugin.source == .repository || secondary?.plugin.source == .repository)
  }

  var isUntrustedRepositoryOnly: Bool {
    !isRepositoryTrusted && primary.plugin.source == .repository
  }

  var editableRoles: [HarnessExtensionRole] {
    guard primary.isActive, let package else { return [] }
    return package.roles.filter { $0.validity == .valid }
  }

  func collisions(in view: HarnessExtensionCatalogView) -> [HarnessExtensionMCPCollision] {
    let origin = HarnessExtensionMCPSource(source: primary.plugin.source, plugin: name)
    return view.mcpCollisions.filter { $0.sources.contains(origin) }
  }

  var allDiagnostics: [HarnessExtensionDiagnostic] {
    var result = primary.plugin.diagnostics
    guard let package else { return result }
    result += package.diagnostics.map(\.diagnostic)
    result += package.skills.flatMap(\.diagnostics)
    result += package.roles.flatMap(\.diagnostics)
    result += package.mcpServers.flatMap(\.diagnostics)
    result += package.hooks.flatMap(\.diagnostics)
    return result
  }

  func severity(in view: HarnessExtensionCatalogView) -> Severity {
    let diagnostics = allDiagnostics
    if isInvalid || diagnostics.contains(where: { $0.severity == .error })
      || !collisions(in: view).isEmpty
    {
      return .error
    }
    if hasUntrustedRepository || package?.incomplete == true || !diagnostics.isEmpty {
      return .warning
    }
    return .ok
  }

  func matches(_ query: String) -> Bool {
    guard !query.isEmpty else { return true }
    let fields =
      [name, manifest?.displayName, manifest?.description].compactMap { $0 }
      + (manifest?.keywords ?? [])
    return fields.contains { $0.localizedCaseInsensitiveContains(query) }
  }
}
