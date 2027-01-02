import Foundation
import Observation

enum HarnessAdapterInvalidationScope: Equatable, Sendable {
  case all
  case installation
  case globalCommand(
    affectedWorkspaces: Set<UUID>, retainedWorkspaces: Set<UUID>, affectsFront: Bool,
    commands: Commands = .all)
  case workspace(UUID, affectsFront: Bool, commands: Commands = .all)

  enum Commands: Equatable, Sendable {
    case all
    case matching(String?)

    func includes(_ command: String?) -> Bool {
      self == .all || self == .matching(command)
    }
  }

  struct ScopedTarget: Equatable, Sendable {
    let workspaces: Set<UUID>
    let includeUnscoped: Bool
    let affectsFront: Bool
    let commands: Commands
  }

  var scopedTarget: ScopedTarget? {
    switch self {
    case .all, .installation:
      nil
    case .globalCommand(let affected, _, let affectsFront, let commands):
      ScopedTarget(
        workspaces: affected, includeUnscoped: true, affectsFront: affectsFront, commands: commands)
    case .workspace(let id, let affectsFront, let commands):
      ScopedTarget(
        workspaces: [id], includeUnscoped: false, affectsFront: affectsFront, commands: commands)
    }
  }
}

enum HarnessCacheValidityScope: Equatable, Sendable {
  case except(Set<UUID>)
  case only(Set<UUID>)

  static let all = Self.except([])

  var isEmpty: Bool {
    if case .only(let retained) = self { return retained.isEmpty }
    return false
  }

  func contains(_ workspaceId: UUID?) -> Bool {
    switch self {
    case .except(let excluded):
      workspaceId.map { !excluded.contains($0) } ?? true
    case .only(let retained):
      workspaceId.map(retained.contains) ?? false
    }
  }

  mutating func expire(for scope: HarnessAdapterInvalidationScope) {
    switch scope {
    case .all, .installation:
      self = .only([])
    case .globalCommand(_, let retained, _, _):
      switch self {
      case .except(let excluded):
        self = .only(retained.subtracting(excluded))
      case .only(let current):
        self = .only(current.intersection(retained))
      }
    case .workspace(let id, _, _):
      switch self {
      case .except(let excluded):
        self = .except(excluded.union([id]))
      case .only(let current):
        self = .only(current.subtracting([id]))
      }
    }
  }

  mutating func expire(
    for scope: HarnessAdapterInvalidationScope, customAdapterCommand: String?
  ) {
    switch scope {
    case .all:
      expire(for: scope)
    case .installation:
      if customAdapterCommand == nil { expire(for: scope) }
    case .globalCommand(_, _, _, let commands), .workspace(_, _, let commands):
      if commands.includes(customAdapterCommand) { expire(for: scope) }
    }
  }

  func subtracting(_ other: Self) -> Self {
    switch (self, other) {
    case (.except(let excluded), .except(let otherExcluded)):
      .only(otherExcluded.subtracting(excluded))
    case (.except(let excluded), .only(let otherRetained)):
      .except(excluded.union(otherRetained))
    case (.only(let retained), .except(let otherExcluded)):
      .only(retained.intersection(otherExcluded))
    case (.only(let retained), .only(let otherRetained)):
      .only(retained.subtracting(otherRetained))
    }
  }

  func intersects(_ other: Self) -> Bool {
    switch (self, other) {
    case (.except, .except):
      true
    case (.except(let excluded), .only(let retained)),
      (.only(let retained), .except(let excluded)):
      !retained.subtracting(excluded).isEmpty
    case (.only(let lhs), .only(let rhs)):
      !lhs.isDisjoint(with: rhs)
    }
  }
}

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
    case .globalCommand(let affected, _, _, _):
      for id in affected {
        workspaceGenerations[kind, default: [:]][id, default: 0] &+= 1
      }
      unscopedGenerations[kind, default: 0] &+= 1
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
