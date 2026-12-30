import Foundation

enum WorktreeCleanClassifier {

  struct Input {
    var worktrees: [GitWorktree] = []
    var localBranches: [GitBranch] = []
    var branchPRStates: [String: BranchPRState] = [:]
    var probes: [String: WorktreeCleanProbe] = [:]
    var probingPaths: Set<String> = []
    var occupancies: [WorktreeOccupancy] = []
  }

  static func rows(_ input: Input) -> [CleanRow] {
    let occupancy = occupancies(
      worktreePaths: input.worktrees.map(\.path), from: input.occupancies)
    let inner = innerWorktrees(among: input.worktrees)
    let branchByName = Dictionary(
      input.localBranches.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
    return classify(
      input.worktrees.map { worktree in
        let probe = input.probes[worktree.path]
        let local = worktree.branch.flatMap { branchByName[$0] }
        let needsBranchTip = worktree.branch != nil && worktree.checkedOutBranch == nil
        let tip = local?.oid ?? (needsBranchTip ? "" : worktree.head)
        let prState: BranchPRState =
          worktree.branch.map { input.branchPRStates[$0] ?? .fetching } ?? .loaded([])
        let prs: [GitHubBranchPR]
        switch prState {
        case .loaded(let loaded): prs = loaded
        case .fetching, .failed: prs = []
        }
        let picked = WorktreeBranchPullRequests(prs)
        let openPR: CleanOpenPR
        switch prState {
        case .fetching: openPR = .pending
        case .failed: openPR = .unverified
        case .loaded: openPR = picked.open.map { .open($0.number) } ?? CleanOpenPR.none
        }
        return WorktreeCleanFacts(
          path: worktree.path, branch: worktree.branch, head: tip,
          hasVerifiedBranchTip: !needsBranchTip
            || !tip.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
          isMain: worktree.isMain, isPrunable: worktree.isPrunable,
          lockReason: worktree.lockReason, upstream: local?.upstream?.short,
          track: local?.upstream?.track,
          closedPR: picked.settled.map {
            WorktreeCleanPR(number: $0.number, isMerged: $0.state == "MERGED", base: $0.baseRefName)
          },
          openPR: openPR,
          status: probe?.status, containment: probe?.containment,
          operation: probe?.operation ?? .unknown, submoduleCommits: probe?.submoduleCommits,
          unreferencedCommits: probe?.unreferencedCommits,
          innerWorktrees: inner[worktree.path] ?? [], occupancy: occupancy[worktree.path],
          isProbing: input.probingPaths.contains(worktree.path))
      })
  }

  static func extraContainmentTargets(
    worktrees: [GitWorktree], branchPullRequests: [String: [GitHubBranchPR]],
    remoteBranchNames: Set<String>, defaultBranch: String
  ) -> [String: [String]] {
    let defaultLocal = GitRemoteBranchRef.originLocalName(defaultBranch)
    var out: [String: [String]] = [:]
    for worktree in worktrees where !worktree.isMain {
      guard let branch = worktree.branch,
        let pr = branchPullRequests[branch].flatMap({ WorktreeBranchPullRequests($0).settled }),
        pr.state == "MERGED",
        pr.baseRefName != defaultLocal, remoteBranchNames.contains("origin/\(pr.baseRefName)")
      else { continue }
      out[worktree.path] = ["origin/\(pr.baseRefName)"]
    }
    return out
  }

  static func classify(_ facts: [WorktreeCleanFacts]) -> [CleanRow] {
    let rows = facts.map { row($0) }
    return [CleanGroup.safe, .caution, .inUse].flatMap { group in
      rows.filter { $0.group == group }
    }
  }

  static func candidateCount(_ rows: [CleanRow]) -> Int {
    rows.filter { $0.group == .safe }.count
  }

  private static func hasHint(_ f: WorktreeCleanFacts) -> Bool {
    f.isGone || f.closedPR?.isMerged == true || f.isPrunable
  }

  private static func passesSafety(_ f: WorktreeCleanFacts) -> Bool {
    guard !f.isMain, f.occupancy == nil, f.lockReason == nil, f.openPR == .none else {
      return false
    }
    guard f.branch == nil || f.hasVerifiedBranchTip else { return false }
    guard f.isPrunable || f.status?.isClean == true else { return false }
    guard f.operation == .none else { return false }
    guard f.submoduleCommits == 0 else { return false }
    guard f.unreferencedCommits == 0 else { return false }
    guard f.innerWorktrees.isEmpty else { return false }
    return isContained(f.containment)
  }

  private static func isContained(_ containment: GitBranchContainment?) -> Bool {
    switch containment {
    case .reachable, .patchEquivalent: return true
    case .unmerged, nil: return false
    }
  }

  private static func group(_ f: WorktreeCleanFacts) -> CleanGroup {
    if f.isMain || f.occupancy != nil { return .inUse }
    return hasHint(f) && passesSafety(f) ? .safe : .caution
  }

  private struct AxisSet {
    let a: [CleanChip]
    let b: [CleanChip]
    let c: [CleanChip]
    let unverified: [CleanChip]
    var vocabulary: [CleanChip] { a + b + c + unverified }
  }

  private static func row(_ f: WorktreeCleanFacts) -> CleanRow {
    let group = group(f)
    let axes = AxisSet(
      a: axisA(f, group), b: group == .inUse ? [] : axisB(f), c: axisC(f),
      unverified: unverified(f, group))
    let vocabulary = axes.vocabulary
    let lossNotes = vocabulary.filter(\.isLoss)
    let cluster = self.cluster(f, group, axes)
    let canDeleteBranch = f.branch != nil && f.hasVerifiedBranchTip
    return CleanRow(
      id: f.path, name: (f.path as NSString).lastPathComponent,
      meta: f.branch ?? abbreviate(f.path), branch: f.branch, head: f.head,
      operation: f.operation, submoduleCommits: f.submoduleCommits,
      unreferencedCommits: f.unreferencedCommits, innerWorktrees: f.innerWorktrees, group: group,
      isReady: !f.isProbing && f.openPR != .pending,
      vocabulary: vocabulary, chips: cluster.chips, lossNotes: lossNotes,
      overflowNotes: cluster.overflow.filter { !lossNotes.contains($0) },
      canDeleteBranch: canDeleteBranch,
      deletesBranchImplicitly: group == .safe && !f.isPrunable && canDeleteBranch)
  }

  private static func cluster(
    _ f: WorktreeCleanFacts, _ group: CleanGroup, _ axes: AxisSet
  ) -> (chips: [CleanChip], overflow: [CleanChip]) {
    let hasMergedPR = axes.b.contains {
      if case .mergedPR = $0 { return true }
      return false
    }
    let demoted =
      hasMergedPR
      ? axes.b.filter {
        if case .mergedInto = $0 { return true }
        return false
      } : []
    let candidates = [axes.a, axes.b.filter { !demoted.contains($0) }, axes.c, axes.unverified]
      .map { $0.filter(\.isPill) }
    let heads = candidates.compactMap(\.first)
    let rest = candidates.flatMap { $0.dropFirst() }
    var pills = heads
    if pills.count > 2 {
      pills = Array(
        (pills.filter { $0.tone == .loss } + pills.filter { $0.tone != .loss }).prefix(2))
    } else if pills.count < 2 {
      pills += rest.prefix(2 - pills.count)
    }
    let plains = axes.a.filter { !$0.isPill } + axes.c.filter { !$0.isPill }
    return (pills + plains, (heads + rest + demoted).filter { !pills.contains($0) })
  }

  private static func axisA(_ f: WorktreeCleanFacts, _ group: CleanGroup) -> [CleanChip] {
    guard group != .inUse else { return [] }
    var out: [CleanChip] = []
    if case .inProgress(let operation) = f.operation {
      out.append(.inProgress(operation))
    }
    if !f.innerWorktrees.isEmpty { out.append(.innerWorktrees(f.innerWorktrees.count)) }
    if !f.isPrunable, let status = f.status {
      if status.modified > 0 { out.append(.uncommitted(status.modified)) }
      if status.untracked > 0 { out.append(.untracked(status.untracked)) }
    }
    if let count = f.submoduleCommits, count > 0 {
      out.append(.submoduleCommits(count))
    }
    if f.isPrunable { out.append(.prunable) }
    return out
  }

  private static func axisB(_ f: WorktreeCleanFacts) -> [CleanChip] {
    var ownCommits = f.unreferencedCommits ?? 0
    if f.branch != nil, case .unmerged(let count) = f.containment { ownCommits += count }
    var out: [CleanChip] = ownCommits > 0 ? [.ownCommits(ownCommits)] : []
    guard f.branch != nil else { return out }
    let contained = isContained(f.containment)
    var isOnRemote = f.upstream != nil && f.track == nil
    var isMerged = false
    var mergedPRBase: String?
    if case .open(let number) = f.openPR { out.append(.openPR(number)) }
    if f.upstream == nil, !contained { out.append(.unpushed) }
    if let ahead = ahead(f.track), ahead > 0, !contained { out.append(.remoteAhead(ahead)) }
    if let pr = f.closedPR, pr.isMerged {
      out.append(.mergedPR(pr.number, base: pr.base))
      mergedPRBase = pr.base
      isMerged = true
    }
    switch f.containment {
    case .patchEquivalent(let target), .reachable(mergedInto: .some(let target)):
      let targetLabel = GitRemoteBranchRef.originLocalName(target)
      if targetLabel != mergedPRBase { out.append(.mergedInto(targetLabel)) }
      isMerged = true
    case .reachable(mergedInto: nil):
      isOnRemote = true
    case .unmerged, nil:
      break
    }
    if isOnRemote, !isMerged { out.append(.onRemote) }
    if f.isGone { out.append(.gone) }
    return out
  }

  private static func unverified(_ f: WorktreeCleanFacts, _ group: CleanGroup) -> [CleanChip] {
    guard group == .caution, !f.isProbing else { return [] }
    let status = !f.isPrunable && f.status == nil
    let operation = f.operation == .unknown
    let submoduleCommits = f.submoduleCommits == nil
    let unreferencedCommits = f.unreferencedCommits == nil
    let containment = f.containment == nil
    let pullRequest = f.openPR == .unverified
    let branchTip = f.branch != nil && !f.hasVerifiedBranchTip
    guard
      status || operation || submoduleCommits || unreferencedCommits || containment || pullRequest
        || branchTip
    else { return [] }
    return [.unverified]
  }

  private static func axisC(_ f: WorktreeCleanFacts) -> [CleanChip] {
    var out: [CleanChip] = []
    if f.lockReason != nil { out.append(.locked) }
    if f.isMain { return out + [.mainWorktree] }
    switch f.occupancy {
    case .tab(cwd: _, agentState: "working"): out.append(.agentWorking)
    case .tab(cwd: _, agentState: "waiting"): out.append(.agentWaiting)
    case .tab: out.append(.tabOpen)
    case .unsavedDocument: out.append(.unsavedDocument)
    case .job: out.append(.usedByJob)
    case nil: break
    }
    return out
  }

  private static func ahead(_ track: GitUpstreamTrack?) -> Int? {
    guard case .counts(let ahead, _) = track else { return nil }
    return ahead
  }

  private static func abbreviate(_ path: String) -> String {
    let home = NSHomeDirectory()
    return path.hasPrefix(home) ? "~" + path.dropFirst(home.count) : path
  }

  static func occupancies(worktreePaths: [String], from all: [WorktreeOccupancy])
    -> [String: WorktreeOccupancy]
  {
    WorktreeTabAssignment.contained(all, path: \.path, in: worktreePaths)
      .compactMapValues { WorktreeTabAssignment.foremost($0, state: \.agentState) }
  }

  static func innerWorktrees(among worktrees: [GitWorktree]) -> [String: Set<String>] {
    let present = worktrees.map(\.path).filter(FileManager.default.fileExists(atPath:))
    var out: [String: Set<String>] = [:]
    for (path, inside) in WorktreeTabAssignment.contained(present, path: { $0 }, in: present) {
      out[path] = Set(inside).subtracting([path])
    }
    return out
  }
}
