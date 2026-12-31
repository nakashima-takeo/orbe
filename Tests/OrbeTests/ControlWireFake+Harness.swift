import Foundation

@testable import Orbe

enum FakeHarnessCall: Equatable {
  case status(workspaceId: UUID?, dir: String?)
  case pluginList(workspaceId: UUID?, dir: String?)
  case pluginSet(plugin: String, enabled: Bool?, scope: HarnessControlScope)
  case pluginRegister(HarnessPluginRegistrationRequest)
  case pluginUpdate(String)
  case pluginAutoUpdateSet(String, enabled: Bool)
  case pluginUnregister(String)
  case agentList(workspaceId: UUID?, dir: String?)
  case priorityList
  case prioritySet(chain: [HarnessFallbackCandidate])
  case priorityNoteSet(key: HarnessFallbackCandidateKey, note: String?)
  case trustList
  case trustRevoke(path: String, kind: HarnessRepositoryScopeKind?)
}

extension FakeControlTarget {
  func controlHarnessStatus(workspaceId: UUID?, dir: String?) -> Result<Any, ControlError> {
    harnessCalls.append(.status(workspaceId: workspaceId, dir: dir))
    return outcome(["targetPath": dir ?? "/tmp"])
  }

  func controlHarnessPluginList(workspaceId: UUID?, dir: String?) -> Result<Any, ControlError> {
    harnessCalls.append(.pluginList(workspaceId: workspaceId, dir: dir))
    return outcome(["plugins": [Any](), "unmatchedOverrides": [Any]()])
  }

  func controlHarnessPluginSet(
    plugin: String, enabled: ClearableValue<Bool>, scope: HarnessControlScope
  ) -> Result<Any, ControlError> {
    harnessCalls.append(.pluginSet(plugin: plugin, enabled: enabled.value, scope: scope))
    return outcome(["ok": true, "plugin": plugin])
  }

  func controlHarnessPluginRegister(_ request: HarnessPluginRegistrationRequest) async
    -> Result<Any, ControlError>
  {
    harnessCalls.append(.pluginRegister(request))
    return outcome(["ok": true, "registered": [Any](), "failed": [Any]()])
  }

  func controlHarnessPluginUpdate(plugin: String) async -> Result<Any, ControlError> {
    harnessCalls.append(.pluginUpdate(plugin))
    return outcome(["ok": true, "plugin": plugin])
  }

  func controlHarnessPluginAutoUpdateSet(plugin: String, enabled: Bool) async
    -> Result<Any, ControlError>
  {
    harnessCalls.append(.pluginAutoUpdateSet(plugin, enabled: enabled))
    return outcome(["ok": true, "plugin": plugin])
  }

  func controlHarnessPluginUnregister(plugin: String) async -> Result<Any, ControlError> {
    harnessCalls.append(.pluginUnregister(plugin))
    return outcome(["ok": true, "plugin": plugin])
  }

  func controlHarnessAgentList(workspaceId: UUID?, dir: String?) -> Result<Any, ControlError> {
    harnessCalls.append(.agentList(workspaceId: workspaceId, dir: dir))
    return outcome(["agents": [Any]()])
  }

  func controlHarnessPriorityList() -> Result<Any, ControlError> {
    harnessCalls.append(.priorityList)
    return outcome(["chain": [Any]()])
  }

  func controlHarnessPrioritySet(chain: [HarnessFallbackCandidate]) -> Result<Any, ControlError> {
    harnessCalls.append(.prioritySet(chain: chain))
    return outcome(["ok": true, "chain": [Any]()])
  }

  func controlHarnessPriorityNoteSet(key: HarnessFallbackCandidateKey, note: String?)
    -> Result<Any, ControlError>
  {
    harnessCalls.append(.priorityNoteSet(key: key, note: note))
    return outcome(["ok": true, "chain": [Any]()])
  }

  func controlHarnessTrustList() -> Result<Any, ControlError> {
    harnessCalls.append(.trustList)
    return outcome(["repositories": [Any]()])
  }

  func controlHarnessTrustRevoke(path: String, kind: HarnessRepositoryScopeKind?)
    -> Result<Any, ControlError>
  {
    harnessCalls.append(.trustRevoke(path: path, kind: kind))
    return outcome(["ok": true, "revoked": false])
  }
}

extension ClearableValue {
  fileprivate var value: Value? {
    if case .set(let value) = self { value } else { nil }
  }
}
