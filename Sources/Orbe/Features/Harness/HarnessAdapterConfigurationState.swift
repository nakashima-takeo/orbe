import Foundation
import Observation

@MainActor
@Observable
final class HarnessAdapterConfigurationState {
  private var globalGenerations: [HarnessAgentKind: UInt64] = [:]
  private var installationGenerations: [HarnessAgentKind: UInt64] = [:]
  private var workspaceGenerations: [HarnessAgentKind: [UUID: UInt64]] = [:]
  private var unscopedGenerations: [HarnessAgentKind: UInt64] = [:]

  func globalGeneration(for kind: HarnessAgentKind) -> UInt64 {
    globalGenerations[kind, default: 0]
  }

  func installationGeneration(for kind: HarnessAgentKind) -> UInt64 {
    installationGenerations[kind, default: 0]
  }

  func workspaceGeneration(for kind: HarnessAgentKind, workspaceId: UUID?) -> UInt64 {
    guard let workspaceId else { return unscopedGenerations[kind, default: 0] }
    return workspaceGenerations[kind]?[workspaceId] ?? 0
  }

  func invalidate(for kind: HarnessAgentKind, scope: HarnessAdapterInvalidationScope = .all) {
    switch scope {
    case .all:
      globalGenerations[kind, default: 0] &+= 1
    case .installation:
      installationGenerations[kind, default: 0] &+= 1
    case .workspaces(let ids, let includeUnscoped, _, _):
      for id in ids {
        workspaceGenerations[kind, default: [:]][id, default: 0] &+= 1
      }
      if includeUnscoped {
        unscopedGenerations[kind, default: 0] &+= 1
      }
    }
  }

  func invalidateAll() {
    for kind in HarnessAgentKind.allCases {
      globalGenerations[kind, default: 0] &+= 1
      installationGenerations[kind, default: 0] &+= 1
    }
  }
}
