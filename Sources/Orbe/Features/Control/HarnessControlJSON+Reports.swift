import Foundation
import OrbeSessionLog

/// 読取 4 動詞が共有する材料。対象 workspace・リポジトリを探したパス・設定 DB のスナップショット・静的に読んだ統一カタログ。
struct HarnessControlInspection {
  let workspaceId: UUID
  let workspaceName: String
  let targetPath: String
  let userRoot: String
  let config: HarnessConfigSnapshot
  let catalog: HarnessExtensionCatalog
}

/// 読取 4 動詞の応答。設定 DB にだけ残りカタログに見当たらない設定には、不在を証明できたか（`orphaned`）、読込の欠落で
/// 証明できないか（`unknown`）を付ける。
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
        "mcpCollisions": full.mcpCollisions.map(mcpCollision),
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

  /// 単発とプラグインの全役割を名前の生 UTF-8 昇順（同名はリポジトリ層が先）に並べ、対象 workspace の優先順を添える。
  static func roleList(_ inspection: HarnessControlInspection) -> [String: Any] {
    let full = inspection.catalog.full
    let standalone = (full.repositoryStandalone.map { [$0] } ?? []) + [full.userStandalone]
    var entries = standalone.flatMap { view in
      view.roles.map {
        let element = Element(isActive: $0.isActive, overrideStatus: $0.overrideStatus)
        return (role: $0.role, element: element)
      }
    }
    for entry in full.plugins {
      let element = Element(isActive: entry.isActive, overrideStatus: entry.overrideStatus)
      entries += (entry.plugin.package?.roles ?? []).map { (role: $0, element: element) }
    }
    let sorted = entries.enumerated().sorted { lhs, rhs in
      let (left, right) = (lhs.element.role, rhs.element.role)
      guard left.name.rawValue.utf8.elementsEqual(right.name.rawValue.utf8) else {
        return left.name < right.name
      }
      if left.source != right.source { return left.source == .repository }
      return lhs.offset < rhs.offset
    }
    let roles = sorted.map { _, entry -> [String: Any] in
      var json = role(entry.role, entry.element)
      json["priority"] = rolePriority(
        inspection.config.resolveRoleFallbackPriority(
          for: entry.role.name.rawValue, workspaceId: inspection.workspaceId))
      return json
    }
    return common(inspection).merging(["roles": roles]) { _, new in new }
  }

  /// 全体の優先順と、対象 workspace から見て設定 DB に優先順がある全役割（生 UTF-8 昇順）。
  static func priorityList(_ inspection: HarnessControlInspection) -> [String: Any] {
    let fallback = inspection.config.fallback
    let names = Set(fallback.globalRoleChains.keys).union(
      fallback.workspaceRoleChains[inspection.workspaceId]?.keys ?? [:].keys)
    let roles = names.sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }.map { name in
      var json = rolePriority(
        inspection.config.resolveRoleFallbackPriority(
          for: name, workspaceId: inspection.workspaceId))
      json["role"] = name
      json["catalogStatus"] = roleCatalogStatus(name, catalog: inspection.catalog)
      return json
    }
    let global = inspection.config.resolveGlobalFallbackPriority(
      workspaceId: inspection.workspaceId)
    return common(inspection).merging(
      ["default": globalPriority(global), "roles": roles]
    ) { _, new in new }
  }

  // MARK: - 共通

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
    let trusted =
      inspection.config.isAvailable
      ? inspection.config.extensions.trustedRepositories[target.scope] : nil
    var json: [String: Any] = [
      "resolved": true, "worktreeRoot": target.worktreeRoot, "scope": scope(target.scope),
      "trusted": trusted != nil,
    ]
    json["trustedAt"] = trusted.map { SessionEvent.iso8601($0.trustedAt) }
    return json
  }

  private static func plugins(_ inspection: HarnessControlInspection) -> [[String: Any]] {
    inspection.catalog.full.plugins.map {
      plugin(
        $0,
        enablement: inspection.config.resolvePluginEnablement(
          for: $0.plugin.name, workspaceId: inspection.workspaceId))
    }
  }

  /// 対象 workspace から見て設定 DB に有効／無効の設定があり、カタログにどの層のプラグインとしても見当たらないもの。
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

  /// 実行用ビューにあれば `active`、全件ビューにあれば `inactive`。どちらにも無いとき、該当する読込に欠落があれば
  /// `unknown`、完全に読めたうえで無ければ `orphaned`。
  static func roleCatalogStatus(_ name: String, catalog: HarnessExtensionCatalog) -> String {
    if catalog.runtime.roles.contains(where: { $0.name.rawValue.utf8.elementsEqual(name.utf8) }) {
      return "active"
    }
    let full = catalog.full
    let standalone = [full.userStandalone] + (full.repositoryStandalone.map { [$0] } ?? [])
    let names =
      standalone.flatMap { $0.roles.map(\.role.name.rawValue) }
      + full.plugins.flatMap { ($0.plugin.package?.roles ?? []).map(\.name.rawValue) }
    if names.contains(where: { $0.utf8.elementsEqual(name.utf8) }) { return "inactive" }
    guard let parsed = HarnessIdentifier.parseRoleName(name), full.repositoryTarget != nil else {
      return "unknown"
    }
    let isIncomplete: Bool
    if let plugin = parsed.plugin {
      isIncomplete =
        full.userPluginsListIncomplete || full.repositoryPluginsListIncomplete
        || full.plugins.contains { entry in
          entry.plugin.name.utf8.elementsEqual(plugin.utf8)
            && (entry.plugin.validity == .invalid || entry.plugin.package?.rolesIncomplete != false)
        }
    } else {
      isIncomplete = standalone.contains { $0.rolesIncomplete }
    }
    return isIncomplete ? "unknown" : "orphaned"
  }
}
