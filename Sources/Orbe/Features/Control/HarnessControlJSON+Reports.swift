import Foundation
import OrbeSessionLog

struct HarnessControlInspection {
  let workspaceId: UUID
  let workspaceName: String
  let targetPath: String
  let userRoot: String
  let config: HarnessConfigSnapshot
  let catalog: HarnessExtensionCatalog
  let pluginChecks: [String: HarnessPluginCoordinator.Check]
}

extension HarnessControlJSON {
  static func status(_ inspection: HarnessControlInspection) -> [String: Any] {
    let full = inspection.catalog.full
    var config: [String: Any] = ["available": inspection.config.isAvailable]
    config["unavailableReason"] = inspection.config.unavailableReason
    var standalone: [String: Any] = ["user": self.standalone(full.userStandalone)]
    standalone["repository"] = full.repositoryStandalone.map(self.standalone)
    return common(inspection).merging(
      [
        "userRoot": inspection.userRoot, "config": config,
        "plugins": plugins(inspection),
        "unmatchedPluginOverrides": unmatchedPluginOverrides(inspection),
        "standalone": standalone,
        "layerDiagnostics": full.layerDiagnostics.map(layerDiagnostic),
      ]
    ) { _, new in new }
  }

  static func pluginList(_ inspection: HarnessControlInspection) -> [String: Any] {
    common(inspection).merging(
      [
        "plugins": plugins(inspection),
        "unmatchedOverrides": unmatchedPluginOverrides(inspection),
      ]
    ) { _, new in new }
  }

  static func agentList(_ inspection: HarnessControlInspection) -> [String: Any] {
    let full = inspection.catalog.full
    let standalone = (full.repositoryStandalone.map { [$0] } ?? []) + [full.userStandalone]
    var entries = standalone.flatMap { view in
      view.agents.map {
        let element = Element(isActive: $0.isActive, overrideStatus: $0.overrideStatus)
        return (agent: $0.agent, element: element)
      }
    }
    for entry in full.plugins {
      let element = Element(isActive: entry.isActive, overrideStatus: entry.overrideStatus)
      entries += (entry.plugin.package?.agents ?? []).map { (agent: $0, element: element) }
    }
    let sorted = entries.sorted { lhs, rhs in
      let (left, right) = (lhs.agent, rhs.agent)
      guard left.name.rawValue.utf8.elementsEqual(right.name.rawValue.utf8) else {
        return left.name < right.name
      }
      if left.source != right.source { return left.source == .repository }
      if !left.filePath.utf8.elementsEqual(right.filePath.utf8) {
        return left.filePath.utf8.lexicographicallyPrecedes(right.filePath.utf8)
      }
      return left.relativePath.utf8.lexicographicallyPrecedes(right.relativePath.utf8)
    }
    let agents = sorted.map { entry in agent(entry.agent, entry.element) }
    return common(inspection).merging(["agents": agents]) { _, new in new }
  }

  private static func common(_ inspection: HarnessControlInspection) -> [String: Any] {
    let full = inspection.catalog.full
    return [
      "workspace": ["id": inspection.workspaceId.uuidString, "name": inspection.workspaceName],
      "targetPath": inspection.targetPath,
      "repository": repository(inspection),
      "incomplete": [
        "userRuntime": full.userRuntimeIncomplete,
        "repositoryRuntime": full.repositoryRuntimeIncomplete,
        "userInspection": full.userInspectionIncomplete,
        "repositoryInspection": full.repositoryInspectionIncomplete,
      ],
    ]
  }

  private static func repository(_ inspection: HarnessControlInspection) -> [String: Any] {
    guard let target = inspection.catalog.full.repositoryTarget else {
      return ["resolved": false, "path": inspection.targetPath, "trusted": false]
    }
    let basis = inspection.config.trustBasis(of: target)
    let json: [String: Any] = [
      "resolved": true, "worktreeRoot": target.worktreeRoot, "scope": scope(target.scope),
      "trusted": basis != nil,
    ]
    return json.merging(basis.map(trust) ?? [:]) { _, new in new }
  }

  private static func plugins(_ inspection: HarnessControlInspection) -> [[String: Any]] {
    inspection.catalog.full.plugins.map { entry in
      let name = entry.plugin.name
      var json = plugin(
        entry,
        enablement: inspection.config.resolvePluginEnablement(
          for: name, workspaceId: inspection.workspaceId))
      if entry.plugin.source == .user {
        json["registration"] = inspection.config.extensions.registeredPlugins
          .first { $0.id == name }
          .map { registration($0, lastCheck: inspection.pluginChecks[name]) }
      }
      return json
    }
  }

  private static func unmatchedPluginOverrides(_ inspection: HarnessControlInspection)
    -> [[String: Any]]
  {
    guard inspection.config.isAvailable else { return [] }
    let full = inspection.catalog.full
    let state = inspection.config.extensions.plugins
    let known = Set(full.plugins.map(\.plugin.name))
    let stored = state.globalDisabled.union(
      state.workspaceOverrides[inspection.workspaceId]?.keys ?? [:].keys)
    let isProvable =
      !full.userPluginsListIncomplete && !full.repositoryPluginsListIncomplete
      && full.repositoryTarget != nil
    return stored.subtracting(known).sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }.map {
      var json = enablementJSON(
        inspection.config.resolvePluginEnablement(for: $0, workspaceId: inspection.workspaceId))
      json["name"] = $0
      json["catalogStatus"] = isProvable ? "orphaned" : "unknown"
      return json
    }
  }
}
