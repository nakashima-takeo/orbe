import Foundation

enum CleanGroup: Equatable {
  case safe, caution, inUse
}

enum CleanTone: Equatable {
  case loss, safe, neutral, danger, status
}

enum CleanChip: Equatable, Identifiable {
  case uncommitted(Int)
  case untracked(Int)
  case submoduleCommits(Int)
  case innerWorktrees(Int)
  case inProgress(GitWorktreeOperation)
  case prunable

  case mergedPR(Int, base: String)
  case mergedInto(String)
  case onRemote
  case remoteAhead(Int)
  case unpushed
  case openPR(Int)
  case gone
  case ownCommits(Int)
  case unverified

  case agentWorking
  case agentWaiting
  case tabOpen
  case unsavedDocument
  case usedByJob
  case locked
  case mainWorktree

  var id: String {
    switch self {
    case .uncommitted(let n): return "uncommitted:\(n)"
    case .untracked(let n): return "untracked:\(n)"
    case .submoduleCommits(let n): return "submoduleCommits:\(n)"
    case .innerWorktrees(let n): return "innerWorktrees:\(n)"
    case .inProgress(let op): return "inProgress:\(op.name)"
    case .prunable: return "prunable"
    case .mergedPR(let n, let base): return "mergedPR:\(n):\(base)"
    case .mergedInto(let branch): return "mergedInto:\(branch)"
    case .onRemote: return "onRemote"
    case .remoteAhead(let n): return "remoteAhead:\(n)"
    case .unpushed: return "unpushed"
    case .openPR(let n): return "openPR:\(n)"
    case .gone: return "gone"
    case .ownCommits(let n): return "ownCommits:\(n)"
    case .unverified: return "unverified"
    case .agentWorking: return "agentWorking"
    case .agentWaiting: return "agentWaiting"
    case .tabOpen: return "tabOpen"
    case .unsavedDocument: return "unsavedDocument"
    case .usedByJob: return "usedByJob"
    case .locked: return "locked"
    case .mainWorktree: return "mainWorktree"
    }
  }

  var tone: CleanTone {
    switch self {
    case .mergedPR, .mergedInto, .onRemote: return .safe
    case .uncommitted, .untracked, .submoduleCommits, .innerWorktrees, .inProgress, .remoteAhead,
      .unpushed, .openPR, .ownCommits, .locked, .agentWaiting, .unsavedDocument, .unverified:
      return .loss
    case .prunable, .gone, .tabOpen, .usedByJob, .mainWorktree:
      return .neutral
    case .agentWorking: return .status
    }
  }

  var isLoss: Bool {
    switch self {
    case .uncommitted, .untracked, .submoduleCommits, .innerWorktrees, .inProgress, .ownCommits,
      .remoteAhead:
      return true
    default: return false
    }
  }

  var isPill: Bool {
    switch self {
    case .agentWorking, .agentWaiting, .tabOpen, .unsavedDocument, .usedByJob, .mainWorktree:
      return false
    default:
      return true
    }
  }
}

struct CleanRow: Identifiable, Equatable {
  let id: String
  let name: String
  let meta: String
  let branch: String?
  let head: String
  let operation: GitWorktreeOperationState
  let submoduleCommits: Int?
  let unreferencedCommits: Int?
  let innerWorktrees: Set<String>
  let group: CleanGroup
  let isReady: Bool
  let vocabulary: [CleanChip]
  let chips: [CleanChip]
  let lossNotes: [CleanChip]
  let overflowNotes: [CleanChip]
  let canDeleteBranch: Bool
  let deletesBranchImplicitly: Bool
}

enum WorktreeOccupancy: Equatable {
  case tab(cwd: String, agentState: String?)
  case unsavedDocument(path: String)
  case job(path: String)

  var path: String {
    switch self {
    case .tab(let cwd, _): return cwd
    case .unsavedDocument(let path), .job(let path): return path
    }
  }

  var agentState: String? {
    switch self {
    case .tab(_, let agentState): return agentState
    case .unsavedDocument, .job: return nil
    }
  }
}

struct WorktreeCleanPR: Equatable {
  let number: Int
  let isMerged: Bool
  let base: String
}

enum BranchPRState: Equatable {
  case fetching
  case loaded([GitHubBranchPR])
  case failed
}

enum CleanOpenPR: Equatable {
  case pending
  case unverified
  case none
  case open(Int)
}

struct WorktreeCleanFacts: Equatable {
  let path: String
  let branch: String?
  let head: String
  let hasVerifiedBranchTip: Bool
  let isMain: Bool
  let isPrunable: Bool
  let lockReason: String?
  let upstream: String?
  let track: GitUpstreamTrack?
  let closedPR: WorktreeCleanPR?
  let openPR: CleanOpenPR
  let status: GitWorktreeStatusCounts?
  let containment: GitBranchContainment?
  let operation: GitWorktreeOperationState
  let submoduleCommits: Int?
  let unreferencedCommits: Int?
  let innerWorktrees: Set<String>
  let occupancy: WorktreeOccupancy?
  let isProbing: Bool

  init(
    path: String, branch: String? = nil, head: String = "", hasVerifiedBranchTip: Bool = true,
    isMain: Bool = false,
    isPrunable: Bool = false, lockReason: String? = nil, upstream: String? = nil,
    track: GitUpstreamTrack? = nil, closedPR: WorktreeCleanPR? = nil,
    openPR: CleanOpenPR = .pending,
    status: GitWorktreeStatusCounts? = nil, containment: GitBranchContainment? = nil,
    operation: GitWorktreeOperationState = .unknown, submoduleCommits: Int? = nil,
    unreferencedCommits: Int? = nil, innerWorktrees: Set<String> = [],
    occupancy: WorktreeOccupancy? = nil, isProbing: Bool = false
  ) {
    self.path = path
    self.branch = branch
    self.head = head
    self.hasVerifiedBranchTip = hasVerifiedBranchTip
    self.isMain = isMain
    self.isPrunable = isPrunable
    self.lockReason = lockReason
    self.upstream = upstream
    self.track = track
    self.closedPR = closedPR
    self.openPR = openPR
    self.status = status
    self.containment = containment
    self.operation = operation
    self.submoduleCommits = submoduleCommits
    self.unreferencedCommits = unreferencedCommits
    self.innerWorktrees = innerWorktrees
    self.occupancy = occupancy
    self.isProbing = isProbing
  }

  var isGone: Bool { track == .gone }
}

struct WorktreeCleanProbe: Equatable {
  var status: GitWorktreeStatusCounts?
  var containment: GitBranchContainment?
  var operation: GitWorktreeOperationState = .unknown
  var submoduleCommits: Int?
  var unreferencedCommits: Int?
}

extension WorktreeCleanProbe {
  init(status: GitWorktreeStatusCounts?, _ postPrune: WorktreeCleanPostPruneProbe) {
    self.init(
      status: status, containment: postPrune.containment, operation: postPrune.operation,
      submoduleCommits: postPrune.submoduleCommits,
      unreferencedCommits: postPrune.unreferencedCommits)
  }
}

struct WorktreeCleanPostPruneProbe: Equatable {
  var containment: GitBranchContainment?
  var operation: GitWorktreeOperationState = .unknown
  var submoduleCommits: Int?
  var unreferencedCommits: Int?
}
