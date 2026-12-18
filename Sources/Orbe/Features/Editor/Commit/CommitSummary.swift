import Foundation

/// コミット一覧（Changes のグラフ・PR のコミット）とコミット概要が共有する、コミット 1 件の概要。
struct CommitSummary: Equatable {
  let oid: String
  let subject: String
  let author: String?
  let authoredAt: Date?
  let isMerge: Bool
  let isUnpushed: Bool
  let localBranches: [String]
  let remoteBranches: [String]

  var shortSha: String { String(oid.prefix(7)) }

  init(
    oid: String, subject: String, author: String?, authoredAt: Date?, isMerge: Bool,
    isUnpushed: Bool, localBranches: [String] = [], remoteBranches: [String] = []
  ) {
    self.oid = oid
    self.subject = subject
    self.author = author.flatMap { $0.isEmpty ? nil : $0 }
    self.authoredAt = authoredAt
    self.isMerge = isMerge
    self.isUnpushed = isUnpushed
    self.localBranches = localBranches
    self.remoteBranches = remoteBranches
  }

  init(_ commit: GitGraphCommit) {
    self.init(
      oid: commit.oid, subject: commit.subject, author: commit.author,
      authoredAt: commit.authoredAt,
      isMerge: commit.isMerge, isUnpushed: !commit.isPushed, localBranches: commit.localBranches,
      remoteBranches: commit.remoteBranches)
  }
}
