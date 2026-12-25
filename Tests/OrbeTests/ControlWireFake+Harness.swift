import Foundation

@testable import Orbe

enum FakeHarnessCall: Equatable {
  case status(workspaceId: UUID?, dir: String?)
  case pluginList(workspaceId: UUID?, dir: String?)
  case pluginSet(plugin: String, enabled: Bool?, scope: HarnessControlScope)
  case roleList(workspaceId: UUID?, dir: String?)
  case priorityList(workspaceId: UUID?, dir: String?)
  case prioritySet(role: String?, chain: [HarnessFallbackCandidate]?, scope: HarnessControlScope)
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

  func controlHarnessRoleList(workspaceId: UUID?, dir: String?) -> Result<Any, ControlError> {
    harnessCalls.append(.roleList(workspaceId: workspaceId, dir: dir))
    return outcome(["roles": [Any]()])
  }

  func controlHarnessPriorityList(workspaceId: UUID?, dir: String?) -> Result<Any, ControlError> {
    harnessCalls.append(.priorityList(workspaceId: workspaceId, dir: dir))
    return outcome(["roles": [Any]()])
  }

  func controlHarnessPrioritySet(
    role: String?, chain: ClearableValue<[HarnessFallbackCandidate]>, scope: HarnessControlScope
  ) -> Result<Any, ControlError> {
    harnessCalls.append(.prioritySet(role: role, chain: chain.value, scope: scope))
    return outcome(["ok": true])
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
