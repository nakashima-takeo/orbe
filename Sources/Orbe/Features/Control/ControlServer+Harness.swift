import Foundation

enum HarnessControlScope: Equatable {
  case global
  case workspace(UUID?)
}

protocol ControlHarnessTarget: AnyObject {
  func controlHarnessStatus(workspaceId: UUID?, dir: String?) -> Result<Any, ControlError>
  func controlHarnessPluginList(workspaceId: UUID?, dir: String?) -> Result<Any, ControlError>
  func controlHarnessPluginSet(
    plugin: String, enabled: ClearableValue<Bool>, scope: HarnessControlScope
  ) -> Result<Any, ControlError>
  func controlHarnessRoleList(workspaceId: UUID?, dir: String?) -> Result<Any, ControlError>
  func controlHarnessPriorityList(workspaceId: UUID?, dir: String?) -> Result<Any, ControlError>
  func controlHarnessPrioritySet(
    role: String?, chain: ClearableValue<[HarnessFallbackCandidate]>, scope: HarnessControlScope
  ) -> Result<Any, ControlError>
  func controlHarnessTrustList() -> Result<Any, ControlError>
  func controlHarnessTrustRevoke(path: String, kind: HarnessRepositoryScopeKind?)
    -> Result<Any, ControlError>
}

extension ControlServer {
  static func harnessStatus(_ target: ControlHarnessTarget, _ p: ControlParams)
    throws(ControlError) -> Result<Any, ControlError>
  {
    let (workspaceId, dir) = try p.harnessInspectionTarget()
    return target.controlHarnessStatus(workspaceId: workspaceId, dir: dir)
  }

  static func harnessPluginList(_ target: ControlHarnessTarget, _ p: ControlParams)
    throws(ControlError) -> Result<Any, ControlError>
  {
    let (workspaceId, dir) = try p.harnessInspectionTarget()
    return target.controlHarnessPluginList(workspaceId: workspaceId, dir: dir)
  }

  static func harnessRoleList(_ target: ControlHarnessTarget, _ p: ControlParams)
    throws(ControlError) -> Result<Any, ControlError>
  {
    let (workspaceId, dir) = try p.harnessInspectionTarget()
    return target.controlHarnessRoleList(workspaceId: workspaceId, dir: dir)
  }

  static func harnessPriorityList(_ target: ControlHarnessTarget, _ p: ControlParams)
    throws(ControlError) -> Result<Any, ControlError>
  {
    let (workspaceId, dir) = try p.harnessInspectionTarget()
    return target.controlHarnessPriorityList(workspaceId: workspaceId, dir: dir)
  }

  static func harnessPluginSet(_ target: ControlHarnessTarget, _ p: ControlParams)
    throws(ControlError) -> Result<Any, ControlError>
  {
    let plugin = try p.optionalString("plugin")
    let enabled = try p.clearableBool("enabled")
    let scope = try p.optionalString("scope")
    let workspaceId = try p.optionalWorkspaceId()
    guard let plugin else { throw p.missing("plugin") }
    guard let enabled else { throw p.missing("enabled") }
    let resolved = try p.harnessScope(scope, workspaceId: workspaceId)
    guard HarnessIdentifier.isValidPluginName(plugin) else {
      throw p.invalidIdentifier("plugin", plugin)
    }
    return target.controlHarnessPluginSet(plugin: plugin, enabled: enabled, scope: resolved)
  }

  static func harnessPrioritySet(_ target: ControlHarnessTarget, _ p: ControlParams)
    throws(ControlError) -> Result<Any, ControlError>
  {
    let role = try p.optionalString("role")
    let chain = try p.clearableObjects("chain")
    let scope = try p.optionalString("scope")
    let workspaceId = try p.optionalWorkspaceId()
    guard let chain else { throw p.missing("chain") }
    let resolved = try p.harnessScope(scope, workspaceId: workspaceId)
    if let role, !HarnessIdentifier.isValidRoleName(role) {
      throw p.invalidIdentifier("role", role)
    }
    return target.controlHarnessPrioritySet(
      role: role, chain: try p.fallbackChain(chain), scope: resolved)
  }

  static func harnessTrustList(_ target: ControlHarnessTarget, _ p: ControlParams)
    throws(ControlError) -> Result<Any, ControlError>
  {
    target.controlHarnessTrustList()
  }

  static func harnessTrustRevoke(_ target: ControlHarnessTarget, _ p: ControlParams)
    throws(ControlError) -> Result<Any, ControlError>
  {
    let path = try p.optionalAbsolutePath("path")
    let kind = try p.optionalString("kind")
    guard let path else { throw p.missing("path") }
    var scopeKind: HarnessRepositoryScopeKind?
    if let kind {
      guard let parsed = HarnessRepositoryScopeKind(rawValue: kind) else {
        throw p.invalid("kind", "pass git or directory")
      }
      scopeKind = parsed
    }
    return target.controlHarnessTrustRevoke(path: path, kind: scopeKind)
  }
}

extension ControlParams {
  fileprivate func harnessInspectionTarget() throws(ControlError) -> (UUID?, String?) {
    (try optionalWorkspaceId(), try optionalAbsolutePath("dir"))
  }

  fileprivate func harnessScope(_ raw: String?, workspaceId: UUID?) throws(ControlError)
    -> HarnessControlScope
  {
    switch raw {
    case nil: throw missing("scope")
    case "global":
      guard workspaceId == nil else {
        throw invalid("workspaceId", "scope global takes no workspaceId")
      }
      return .global
    case "workspace": return .workspace(workspaceId)
    default: throw invalid("scope", "pass global or workspace")
    }
  }

  fileprivate func invalidIdentifier(_ key: String, _ raw: String) -> ControlError {
    let label = HarnessTextSanitizer.sanitizeTitle(raw, limit: 120)
    return label.isEmpty ? invalid(key) : invalid(key, label)
  }

  fileprivate func fallbackChain(_ raw: ClearableValue<[[String: Any]]>) throws(ControlError)
    -> ClearableValue<[HarnessFallbackCandidate]>
  {
    guard case .set(let items) = raw else { return .clear }
    guard items.count <= HarnessFallbackCandidate.maxChainCount else {
      throw invalid(
        "chain", "at most \(HarnessFallbackCandidate.maxChainCount) candidates allowed")
    }
    var chain: [HarnessFallbackCandidate] = []
    for (index, item) in items.enumerated() {
      let fields = try ControlParams(
        item, accepting: ["cli": .string, "model": .string], prefix: "chain[\(index)].")
      let cli = try fields.string("cli")
      let model = try fields.string("model")
      guard let kind = HarnessAgentKind(rawValue: cli) else {
        throw fields.invalid("cli", "pass claude, codex, or agy")
      }
      guard HarnessIdentifier.isValidModelName(model) else { throw fields.invalid("model") }
      let candidate = HarnessFallbackCandidate(kind: kind, model: model)
      guard !chain.contains(candidate) else {
        throw invalid("chain", "duplicate candidate \(cli):\(model)")
      }
      chain.append(candidate)
    }
    return .set(chain)
  }
}
