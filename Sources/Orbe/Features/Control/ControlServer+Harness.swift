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
  func controlHarnessAgentList(workspaceId: UUID?, dir: String?) -> Result<Any, ControlError>
  func controlHarnessPriorityList() -> Result<Any, ControlError>
  func controlHarnessPrioritySet(chain: [HarnessFallbackCandidate]) -> Result<Any, ControlError>
  func controlHarnessPriorityNoteSet(key: HarnessFallbackCandidateKey, note: String?)
    -> Result<Any, ControlError>
  func controlHarnessTrustList() -> Result<Any, ControlError>
  func controlHarnessTrustRevoke(path: String, kind: HarnessRepositoryScopeKind?)
    -> Result<Any, ControlError>
  func controlOpenConversation(
    _ conversations: [StepConversation]
  ) -> Result<[String: Any], ControlError>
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

  static func harnessAgentList(_ target: ControlHarnessTarget, _ p: ControlParams)
    throws(ControlError) -> Result<Any, ControlError>
  {
    let (workspaceId, dir) = try p.harnessInspectionTarget()
    return target.controlHarnessAgentList(workspaceId: workspaceId, dir: dir)
  }

  static func harnessPriorityList(_ target: ControlHarnessTarget, _ p: ControlParams)
    throws(ControlError) -> Result<Any, ControlError>
  {
    target.controlHarnessPriorityList()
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
    return target.controlHarnessPluginSet(
      plugin: try p.harnessPluginName(plugin), enabled: enabled, scope: resolved)
  }

  static func harnessPrioritySet(_ target: ControlHarnessTarget, _ p: ControlParams)
    throws(ControlError) -> Result<Any, ControlError>
  {
    guard let chain = try p.clearableObjects("chain") else { throw p.missing("chain") }
    return target.controlHarnessPrioritySet(chain: try p.fallbackChain(chain))
  }

  static func harnessPriorityNoteSet(_ target: ControlHarnessTarget, _ p: ControlParams)
    throws(ControlError) -> Result<Any, ControlError>
  {
    let cli = try p.string("cli")
    let model = try p.string("model")
    guard let note = try p.clearableString("note") else { throw p.missing("note") }
    let key = try p.fallbackCandidateKey(cli: cli, model: model)
    return target.controlHarnessPriorityNoteSet(key: key, note: try p.priorityNote(note))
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
  func harnessPluginName(_ raw: String) throws(ControlError) -> String {
    guard HarnessIdentifier.isValidPluginName(raw) else { throw invalidIdentifier("plugin", raw) }
    return raw
  }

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
    -> [HarnessFallbackCandidate]
  {
    guard case .set(let items) = raw else { return [] }
    guard items.count <= HarnessFallbackCandidate.maxChainCount else {
      throw invalid(
        "chain", "at most \(HarnessFallbackCandidate.maxChainCount) candidates allowed")
    }
    var chain: [HarnessFallbackCandidate] = []
    var seen: Set<HarnessFallbackCandidateKey> = []
    for (index, item) in items.enumerated() {
      let fields = try ControlParams(
        item, accepting: ["cli": .string, "model": .string, "note": .clearable(.string)],
        prefix: "chain[\(index)].")
      let cli = try fields.string("cli")
      let model = try fields.string("model")
      let note = try fields.clearableString("note")
      let key = try fields.fallbackCandidateKey(cli: cli, model: model)
      let candidate = HarnessFallbackCandidate(
        kind: key.kind, model: key.model, note: try fields.priorityNote(note ?? .clear))
      guard seen.insert(key).inserted else {
        throw invalid("chain", "duplicate candidate \(cli):\(model)")
      }
      chain.append(candidate)
    }
    return chain
  }

  fileprivate func fallbackCandidateKey(cli: String, model: String) throws(ControlError)
    -> HarnessFallbackCandidateKey
  {
    guard let kind = HarnessAgentKind(rawValue: cli) else {
      throw invalid("cli", "pass claude, codex, or agy")
    }
    guard HarnessIdentifier.isValidModelName(model) else { throw invalid("model") }
    return HarnessFallbackCandidateKey(kind: kind, model: model)
  }

  fileprivate func priorityNote(_ raw: ClearableValue<String>) throws(ControlError) -> String? {
    guard case .set(let text) = raw else { return nil }
    switch HarnessFallbackCandidate.normalizeNote(text) {
    case .success(let note): return note
    case .failure(.containsNewline):
      throw invalid("note", "must be a single line without newlines")
    case .failure(.containsForbiddenCharacter):
      throw invalid("note", "contains unsupported control or hidden characters")
    case .failure(.tooLong(let maxScalars)):
      throw invalid("note", "must be at most \(maxScalars) Unicode scalars")
    }
  }
}
