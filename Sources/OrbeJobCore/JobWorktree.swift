import Foundation

/// 実行が専用に作った git worktree（作業場）の記録。
public struct JobWorktree: Equatable, Sendable {
  public enum State: String, CaseIterable, Sendable {
    /// これから作るか、作っている途中。
    case creating
    case ready
    /// これから消すか、消している途中。
    case removing
    case removed
    /// 消さずに残した。
    case kept
  }

  public var state: State
  /// リポジトリの main worktree のパス。
  public let repository: String
  /// 作業場の根のパス。
  public let path: String
  public let branch: String
  /// ステップを動かすフォルダの、作業場の根からの相対パス。根なら空。
  public let folder: String
  /// もとにしたコミット。
  public let commit: String
  /// もとにするリモートのブランチを fetch できず、手元の内容で作ったときの、fetch の失敗の理由。
  public let fetchFailure: String?
  /// 残した理由か、消した後に残っているもの。
  public var reason: String?

  public init(
    state: State, repository: String, path: String, branch: String, folder: String, commit: String,
    fetchFailure: String? = nil, reason: String? = nil
  ) {
    self.state = state
    self.repository = repository
    self.path = path
    self.branch = branch
    self.folder = folder
    self.commit = commit
    self.fetchFailure = fetchFailure
    self.reason = reason
  }

  public static func branch(job: String, run: UUID) -> String {
    let id = run.uuidString.lowercased().filter { $0 != "-" }
    return "orbe-job/\(job)-\(id.prefix(12))"
  }

  /// ステップを動かすフォルダ。
  public var directory: String { folder.isEmpty ? path : "\(path)/\(folder)" }

  public var note: String? {
    let notes = [fetchFailure, reason].compactMap(\.self)
    return notes.isEmpty ? nil : notes.joined(separator: "; ")
  }

  public func with(_ state: State, reason: String? = nil) -> JobWorktree {
    var worktree = self
    worktree.state = state
    worktree.reason = reason
    return worktree
  }
}

extension JobWorktree.State {
  /// 片付けが済んでいる。
  public var isSettled: Bool { self == .removed || self == .kept }
}

// MARK: - 消してよいかの判断

/// 作業場を消すと、失われるか壊れるもの。値が nil の項目は、確かめられなかったもの。
public struct JobWorktreeFindings: Equatable, Sendable {
  public struct Listing: Equatable, Sendable {
    /// ロックの理由。書かれていなければ空で、ロックしていなければ nil。
    public let lock: String?
    /// 中にある別の worktree のパス。
    public let innerWorktrees: [String]

    public init(lock: String?, innerWorktrees: [String]) {
      self.lock = lock
      self.innerWorktrees = innerWorktrees
    }
  }

  public struct Changes: Equatable, Sendable {
    public let uncommitted: Int
    public let untracked: Int

    public init(uncommitted: Int, untracked: Int) {
      self.uncommitted = uncommitted
      self.untracked = untracked
    }
  }

  public enum Operation: Equatable, Sendable {
    case none
    case stopped(String)
  }

  public var listing: Listing?
  /// どのブランチ・タグ・リモートにも無いコミットの数。
  public var unreferencedCommits: Int?
  /// サブモジュールの、リモートに無いコミットの数。
  public var submoduleCommits: Int?
  public var changes: Changes?
  /// 途中で止まっている git の操作。
  public var operation: Operation?

  public init(
    listing: Listing? = nil, unreferencedCommits: Int? = nil, submoduleCommits: Int? = nil,
    changes: Changes? = nil, operation: Operation? = nil
  ) {
    self.listing = listing
    self.unreferencedCommits = unreferencedCommits
    self.submoduleCommits = submoduleCommits
    self.changes = changes
    self.operation = operation
  }
}

extension JobWorktree {
  public enum Verdict: Equatable, Sendable {
    case remove
    case keep(reason: String?)
  }

  /// 方針と、実行の終わり方だけで決まる答え。`status` は、終わった実行の状態。
  public static func verdict(
    _ cleanup: JobLocation.Cleanup, after status: JobRunStatus
  ) -> Verdict {
    switch cleanup {
    case .removeOnSuccess:
      status == .succeeded ? .remove : .keep(reason: "the run \(status.pastTense)")
    case .removeAlways: .remove
    case .keep: .keep(reason: nil)
    }
  }

  /// 方針では消す作業場を、本当に消してよいか。`occupant` は、作業場を使っているもの。
  public static func verdict(
    _ cleanup: JobLocation.Cleanup, after status: JobRunStatus, occupant: String?,
    _ findings: JobWorktreeFindings
  ) -> Verdict {
    if case .keep(let reason) = verdict(cleanup, after: status) { return .keep(reason: reason) }
    // 二度と戻せないものは、どの方針でも失わない。
    let losses = [occupant] + findings.permanentLosses
    let work = cleanup == .removeAlways ? [] : findings.unfinishedWork
    if let reason = (losses + work).compactMap(\.self).first { return .keep(reason: reason) }
    if let unchecked = findings.unchecked { return .keep(reason: "could not check \(unchecked)") }
    return .remove
  }
}

extension JobWorktreeFindings {
  fileprivate var permanentLosses: [String?] {
    [
      listing?.lock.map { $0.isEmpty ? "it is locked" : "it is locked: \($0)" },
      listing?.innerWorktrees.first.map { "another worktree is inside it: \($0)" },
      Self.count(unreferencedCommits, "commit").map { "\($0) on no branch, tag or remote" },
      Self.count(submoduleCommits, "submodule commit").map { "\($0) not on a remote" },
    ]
  }

  fileprivate var unfinishedWork: [String?] {
    var stopped: String?
    if case .stopped(let name) = operation { stopped = "a \(name) has not finished" }
    return [
      Self.count(changes?.uncommitted, "uncommitted file"),
      Self.count(changes?.untracked, "untracked file"), stopped,
    ]
  }

  fileprivate var unchecked: String? {
    if listing == nil { return "the worktrees of the repository" }
    if unreferencedCommits == nil { return "its commits" }
    if submoduleCommits == nil { return "the commits of its submodules" }
    if changes == nil { return "its uncommitted changes" }
    if operation == nil { return "for an unfinished git operation" }
    return nil
  }

  private static func count(_ count: Int?, _ unit: String) -> String? {
    guard let count, count > 0 else { return nil }
    return count == 1 ? "1 \(unit)" : "\(count) \(unit)s"
  }
}

extension JobRunStatus {
  fileprivate var pastTense: String {
    switch self {
    case .cancelled, .skipped: "was \(rawValue)"
    default: rawValue
    }
  }
}
