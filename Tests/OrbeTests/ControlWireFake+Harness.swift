import Foundation

@testable import Orbe

/// ハーネスの 8 動詞が target へ渡したもの。`.clear` は `nil` で記録する。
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

/// ハーネスの 8 動詞。受け取った値を記録し、ドメインは実行しない。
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
  /// 指定された値。`.clear` は nil。
  fileprivate var value: Value? {
    if case .set(let value) = self { value } else { nil }
  }
}
