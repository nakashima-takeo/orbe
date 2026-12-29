import Foundation

enum GitBranchContainment: Equatable {
  case reachable(mergedInto: String?)
  case patchEquivalent(target: String)
  case unmerged(count: Int)
}

extension GitRepo {

  private struct ContainmentProbe {
    let branchOrCommit: String
    let reachCount: Int?
  }

  func branchContainment(
    branchOrCommit: String, targets: [String],
    completion: @escaping (GitBranchContainment?) -> Void
  ) {
    runner.run(
      ["rev-list", "--count", branchOrCommit, "--not", "--remotes=origin", "--"], cwd: root
    ) { output in
      let reachCount =
        output.isSuccess
        ? Int(output.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines)) : nil
      let probe = ContainmentProbe(
        branchOrCommit: branchOrCommit, reachCount: reachCount)
      if reachCount == 0 {
        self.firstAncestorTarget(probe, targets: targets[...]) { target in
          completion(.reachable(mergedInto: target))
        }
        return
      }
      self.cherryStage(probe, targets: targets[...], succeeded: [], completion: completion)
    }
  }

  private func firstAncestorTarget(
    _ probe: ContainmentProbe, targets: ArraySlice<String>,
    completion: @escaping (String?) -> Void
  ) {
    guard let target = targets.first else {
      completion(nil)
      return
    }
    runner.run(
      ["merge-base", "--is-ancestor", probe.branchOrCommit, target], cwd: root
    ) { output in
      guard output.isSuccess else {
        self.firstAncestorTarget(probe, targets: targets.dropFirst(), completion: completion)
        return
      }
      completion(target)
    }
  }

  private func cherryStage(
    _ probe: ContainmentProbe, targets: ArraySlice<String>,
    succeeded: [(target: String, plus: Int)],
    completion: @escaping (GitBranchContainment?) -> Void
  ) {
    guard let target = targets.first else {
      guard let plusMin = succeeded.map(\.plus).min() else {
        completion(nil)
        return
      }
      let count = probe.reachCount.map { min($0, plusMin) } ?? plusMin
      self.squashStage(
        probe, targets: succeeded.map(\.target)[...], count: count, completion: completion)
      return
    }
    runner.run(
      ["cherry", target, probe.branchOrCommit], cwd: root
    ) { output in
      guard output.isSuccess else {
        self.cherryStage(
          probe, targets: targets.dropFirst(), succeeded: succeeded, completion: completion)
        return
      }
      let plus = output.stdoutText.split(separator: "\n").filter { $0.hasPrefix("+") }.count
      guard plus > 0 else {
        completion(.patchEquivalent(target: target))
        return
      }
      self.cherryStage(
        probe, targets: targets.dropFirst(), succeeded: succeeded + [(target, plus)],
        completion: completion)
    }
  }

  private func squashStage(
    _ probe: ContainmentProbe, targets: ArraySlice<String>, count: Int, unresolved: Bool = false,
    completion: @escaping (GitBranchContainment?) -> Void
  ) {
    guard let target = targets.first else {
      completion(unresolved ? nil : .unmerged(count: count))
      return
    }
    squashMergedCheck(probe, target: target) { merged in
      guard merged == true else {
        self.squashStage(
          probe, targets: targets.dropFirst(), count: count,
          unresolved: unresolved || merged == nil, completion: completion)
        return
      }
      completion(.patchEquivalent(target: target))
    }
  }

  private func squashMergedCheck(
    _ probe: ContainmentProbe, target: String, completion: @escaping (Bool?) -> Void
  ) {
    runner.run(
      ["merge-base", target, probe.branchOrCommit], cwd: root
    ) { base in
      guard base.isSuccess else {
        completion(nil)
        return
      }
      let mergeBase = base.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines)
      self.runner.run(
        ["rev-parse", "\(probe.branchOrCommit)^{tree}"], cwd: self.root
      ) { tree in
        guard tree.isSuccess else {
          completion(nil)
          return
        }
        let treeOid = tree.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines)
        self.runner.run(
          [
            "-c", "user.name=orbe", "-c", "user.email=orbe@localhost",
            "commit-tree", treeOid, "-p", mergeBase, "-m", "_",
          ], cwd: self.root
        ) { synthesized in
          guard synthesized.isSuccess else {
            completion(nil)
            return
          }
          let oid = synthesized.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines)
          self.runner.run(
            ["cherry", target, oid], cwd: self.root
          ) { cherry in
            guard cherry.isSuccess else {
              completion(nil)
              return
            }
            completion(cherry.stdoutText.hasPrefix("-"))
          }
        }
      }
    }
  }
}
