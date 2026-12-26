import Foundation

struct WorktreeBaseFacts: Equatable {
  var previous: String?
  var defaultBranch: String
  var current: String?
}

enum WorktreeBaseRole: Hashable {
  case previous, defaultBranch, current
  case picked
  case other
}

struct WorktreeBaseChoice: Equatable {
  let role: WorktreeBaseRole
  let base: WorktreeBase?
  let name: String
}

enum WorktreeBaseChoices {
  static func build(facts: WorktreeBaseFacts?, picked: String?) -> [WorktreeBaseChoice] {
    var candidates: [WorktreeBaseChoice] = []
    if let facts {
      if let previous = facts.previous {
        let inheritsDefault =
          previous == facts.defaultBranch
          && GitRemoteBranchRef.originBranch(facts.defaultBranch) != nil
        let base: WorktreeBase = inheritsDefault ? .defaultBranch : .ref(previous)
        candidates.append(.init(role: .previous, base: base, name: previous))
      }
      candidates.append(
        .init(role: .defaultBranch, base: .defaultBranch, name: facts.defaultBranch))
      if let current = facts.current {
        candidates.append(.init(role: .current, base: .ref(current), name: current))
      }
    }
    if let picked {
      candidates.append(.init(role: .picked, base: .ref(picked), name: picked))
    }
    var seen: Set<String> = []
    let unique = candidates.filter { seen.insert($0.name).inserted }
    return unique + [.init(role: .other, base: nil, name: "")]
  }

  static func initialRole(in choices: [WorktreeBaseChoice]) -> WorktreeBaseRole? {
    [.previous, .defaultBranch].first { role in choices.contains { $0.role == role } }
  }
}

struct WorktreeBaseCandidate: Equatable {
  let name: String
  let relativeDate: String
  let isRemote: Bool
}
