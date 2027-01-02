import Foundation
import Observation

@MainActor
@Observable
final class HarnessAdapterConfigurationState {
  private var globalGenerations: [HarnessAgentKind: UInt64] = [:]
  private var installationGenerations: [HarnessAgentKind: UInt64] = [:]
  private var workspaceGenerations: [HarnessAgentKind: [UUID: UInt64]] = [:]

  func globalGeneration(for kind: HarnessAgentKind) -> UInt64 {
    globalGenerations[kind, default: 0]
  }

  func installationGeneration(for kind: HarnessAgentKind) -> UInt64 {
    installationGenerations[kind, default: 0]
  }

  func workspaceGeneration(for kind: HarnessAgentKind, workspaceId: UUID?) -> UInt64 {
    guard let workspaceId else { return 0 }
    return workspaceGenerations[kind]?[workspaceId] ?? 0
  }

  func invalidate(for kind: HarnessAgentKind, scope: HarnessAdapterInvalidationScope = .all) {
    switch scope {
    case .all, .installation:
      globalGenerations[kind, default: 0] &+= 1
      installationGenerations[kind, default: 0] &+= 1
    case .workspace(let id, _, _):
      workspaceGenerations[kind, default: [:]][id, default: 0] &+= 1
    }
  }

  func invalidateAll() {
    for kind in HarnessAgentKind.allCases {
      globalGenerations[kind, default: 0] &+= 1
      installationGenerations[kind, default: 0] &+= 1
    }
  }
}
