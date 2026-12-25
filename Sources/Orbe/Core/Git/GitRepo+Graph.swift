import Foundation

struct GitCommitGraph: Equatable {
  let commits: [GitGraphCommit]
  let hasMore: Bool
}

struct GitGraphCommit: Equatable {
  let oid: String
  let subject: String
  let author: String
  let authoredAt: Date?
  let isMerge: Bool
  let localBranches: [String]
  let remoteBranches: [String]
  let isPushed: Bool
}

struct GitUnpushedCommits: Equatable {
  let commits: [GitUnpushedCommit]
  let hasMore: Bool
}

struct GitUnpushedCommit: Equatable {
  let oid: String
  let subject: String
  let author: String
  let authoredAt: Date?
  let isMerge: Bool
}

extension GitRepo {
  func commitGraph(limit: Int, completion: @escaping (GitCommitGraph?) -> Void) {
    runner.run(["rev-parse", "--symbolic-full-name", "@{upstream}"], cwd: root) { output in
      let upstream = output.stdoutText.trimmingCharacters(in: .newlines)
      let hasUpstream = output.isSuccess && !upstream.isEmpty
      let refs = ["HEAD"] + (hasUpstream ? [upstream] : [])
      self.runner.run(
        [
          "log", "--topo-order", "--no-color", "--no-show-signature", "--encoding=UTF-8", "-z",
          "--format=%H%x00%an%x00%at%x00%P%x00%s", "--max-count=\(limit + 1)", "--ignore-missing",
          "--end-of-options",
        ] + refs + ["--"], cwd: self.root,
        transform: { $0.isSuccess ? Self.parseLog($0.stdout) : nil },
        completion: { listed in
          guard let listed else {
            guard !hasUpstream else { return completion(nil) }
            self.probeEmptyGraph(completion: completion)
            return
          }
          self.decorate(listed, limit: limit, completion: completion)
        })
    }
  }

  private func probeEmptyGraph(completion: @escaping (GitCommitGraph?) -> Void) {
    probeUnbornHead { unborn in
      completion(unborn ? GitCommitGraph(commits: [], hasMore: false) : nil)
    }
  }

  private func probeUnbornHead(completion: @escaping (Bool) -> Void) {
    runner.run(["rev-parse", "-q", "--verify", "HEAD^{commit}"], cwd: root) { probe in
      completion(probe.exited && probe.status == 1)
    }
  }

  func unpushedCommits(limit: Int, completion: @escaping (GitUnpushedCommits?) -> Void) {
    guard limit >= 0 else { return completion(GitUnpushedCommits(commits: [], hasMore: false)) }
    runner.run(
      [
        "log", "--topo-order", "--no-color", "--no-show-signature", "--encoding=UTF-8", "-z",
        "--format=%H%x00%an%x00%at%x00%P%x00%s", "--max-count=\(limit + 1)", "--ignore-missing",
        "HEAD", "--not", "--remotes", "--",
      ], cwd: root,
      transform: { $0.isSuccess ? Self.parseLog($0.stdout) : nil },
      completion: { listed in
        guard let listed else {
          self.probeUnbornHead { unborn in
            completion(unborn ? GitUnpushedCommits(commits: [], hasMore: false) : nil)
          }
          return
        }
        let shown = Array(listed.prefix(limit))
        self.shallowBoundaryMerges(in: shown) { shallowMerges in
          let commits = shown.map {
            GitUnpushedCommit(
              oid: $0.oid, subject: $0.subject, author: $0.author, authoredAt: $0.authoredAt,
              isMerge: shallowMerges[$0.oid] ?? $0.isMerge)
          }
          completion(GitUnpushedCommits(commits: commits, hasMore: listed.count > limit))
        }
      })
  }

  func isCommitInGraphScope(_ oid: String, completion: @escaping (Bool?) -> Void) {
    isAncestor(oid, of: "HEAD") { inHead in
      guard let inHead else { return completion(nil) }
      if inHead { return completion(true) }
      let args = ["rev-parse", "--symbolic-full-name", "@{upstream}"]
      self.runner.run(args, cwd: self.root) { output in
        guard output.exited else { return completion(nil) }
        let upstream = output.stdoutText.trimmingCharacters(in: .newlines)
        guard output.isSuccess, !upstream.isEmpty else { return completion(false) }
        self.isAncestor(oid, of: upstream, completion: completion)
      }
    }
  }

  func isCommitInRange(
    _ oid: String, after base: String, upTo head: String, completion: @escaping (Bool?) -> Void
  ) {
    isAncestor(oid, of: head) { inHead in
      guard let inHead else { return completion(nil) }
      guard inHead else { return completion(false) }
      self.isAncestor(oid, of: base) { inBase in
        guard let inBase else { return completion(nil) }
        completion(!inBase)
      }
    }
  }

  private func isAncestor(
    _ oid: String, of target: String, completion: @escaping (Bool?) -> Void
  ) {
    runner.run(
      ["merge-base", "--is-ancestor", "--end-of-options", oid, target], cwd: root,
      transform: { output -> Bool? in
        guard output.exited else { return nil }
        switch output.status {
        case 0: return true
        case 1: return false
        default: return nil
        }
      },
      completion: completion)
  }

  func headPush(completion: @escaping ((commit: String, isPushed: Bool)?) -> Void) {
    runner.run(["rev-parse", "-q", "--verify", "HEAD^{commit}"], cwd: root) { parsed in
      let commit = parsed.stdoutText.trimmingCharacters(in: .newlines)
      guard parsed.isSuccess, !commit.isEmpty else { return completion(nil) }
      self.isPushed(commit, handle: GitRunner.Handle()) { pushed in
        completion((try? pushed.get()).map { (commit, $0) })
      }
    }
  }

  func isPushed(
    _ revision: String, handle: GitRunner.Handle,
    completion: @escaping (Result<Bool, GitWriteFailure>) -> Void
  ) {
    runner.run(
      ["rev-list", "-n", "1", revision, "--not", "--remotes", "--"], cwd: root, handle: handle
    ) { listed in
      if let failure = GitWriteFailure.of(listed) { return completion(.failure(failure)) }
      completion(.success(listed.stdoutText.isEmpty))
    }
  }

  private func decorate(
    _ listed: [LoggedCommit], limit: Int, completion: @escaping (GitCommitGraph?) -> Void
  ) {
    branchTips { tips in
      guard let tips else { return completion(nil) }
      let shown = Array(listed.prefix(limit))
      self.unpushed(shown.map(\.oid), hasRemotes: !tips.remote.isEmpty) { unpushed in
        guard let unpushed else { return completion(nil) }
        self.shallowBoundaryMerges(in: shown) { shallowMerges in
          let commits = shown.map {
            GitGraphCommit(
              oid: $0.oid, subject: $0.subject, author: $0.author, authoredAt: $0.authoredAt,
              isMerge: shallowMerges[$0.oid] ?? $0.isMerge,
              localBranches: tips.local[$0.oid] ?? [], remoteBranches: tips.remote[$0.oid] ?? [],
              isPushed: !unpushed.contains($0.oid))
          }
          completion(GitCommitGraph(commits: commits, hasMore: listed.count > limit))
        }
      }
    }
  }

  private func shallowBoundaryMerges(
    in shown: [LoggedCommit], completion: @escaping ([String: Bool]) -> Void
  ) {
    let boundaries = shallowBoundaries()
    guard !boundaries.isEmpty else { return completion([:]) }
    let targets = shown.map(\.oid).filter { boundaries.contains($0) }
    guard !targets.isEmpty else { return completion([:]) }
    runner.run(
      ["cat-file", "--batch"], cwd: root,
      stdin: Data(targets.map { $0 + "\n" }.joined().utf8),
      transform: { $0.isSuccess ? Self.parseBatchCommitMerges($0.stdout) : [:] },
      completion: completion)
  }

  static func parseBatchCommitMerges(_ data: Data) -> [String: Bool] {
    var result: [String: Bool] = [:]
    var offset = data.startIndex
    while offset < data.endIndex {
      guard let lineEnd = data[offset...].firstIndex(of: 0x0A) else { break }
      let header = String(bytes: data[offset..<lineEnd], encoding: .utf8) ?? ""
      offset = data.index(after: lineEnd)
      let fields = header.split(separator: " ")
      if fields.count == 2 && fields[1] == "missing" { continue }
      guard fields.count == 3, let size = Int(fields[2]), size >= 0,
        let contentEnd = data.index(offset, offsetBy: size, limitedBy: data.endIndex)
      else { break }
      if fields[1] == "commit" {
        result[String(fields[0])] =
          rawCommitParents(from: Data(data[offset..<contentEnd])).count >= 2
      }
      offset = contentEnd
      if offset < data.endIndex && data[offset] == 0x0A {
        offset = data.index(after: offset)
      }
    }
    return result
  }

  private struct LoggedCommit {
    let oid: String
    let author: String
    let authoredAt: Date?
    let isMerge: Bool
    let subject: String
  }

  private static func parseLog(_ data: Data) -> [LoggedCommit] {
    let fields = data.split(separator: 0, omittingEmptySubsequences: false)
    guard fields.count >= 5 else { return [] }
    return stride(from: 0, to: fields.count - 4, by: 5).map {
      LoggedCommit(
        oid: String(bytes: fields[$0], encoding: .utf8) ?? "",
        author: GitRunner.lossyUTF8(fields[$0 + 1]),
        authoredAt: String(bytes: fields[$0 + 2], encoding: .utf8)
          .flatMap(TimeInterval.init).map(Date.init(timeIntervalSince1970:)),
        isMerge: fields[$0 + 3].split(separator: 0x20).count >= 2,
        subject: GitRunner.lossyUTF8(fields[$0 + 4]))
    }
  }

  private func branchTips(
    completion: @escaping ((local: [String: [String]], remote: [String: [String]])?) -> Void
  ) {
    runner.run(
      [
        "for-each-ref", "--format=%(objectname) %(refname) %(symref)", "refs/heads", "refs/remotes",
      ], cwd: root
    ) { output in
      guard output.isSuccess else { return completion(nil) }
      var local: [String: [String]] = [:]
      var remote: [String: [String]] = [:]
      for line in output.stdoutText.split(separator: "\n") {
        let fields = line.split(separator: " ", omittingEmptySubsequences: false)
        guard fields.count == 3, fields[2].isEmpty else { continue }
        let oid = String(fields[0])
        let ref = fields[1]
        if ref.hasPrefix("refs/heads/") {
          local[oid, default: []].append(String(ref.dropFirst("refs/heads/".count)))
        } else if ref.hasPrefix("refs/remotes/") {
          remote[oid, default: []].append(String(ref.dropFirst("refs/remotes/".count)))
        }
      }
      completion((local, remote))
    }
  }

  func remoteTrackingRefs(completion: @escaping ([String: String]?) -> Void) {
    runner.run(
      ["for-each-ref", "--format=%(refname)%00%(objectname)", "refs/remotes"], cwd: root
    ) { output in
      guard output.isSuccess else { return completion(nil) }
      var refs: [String: String] = [:]
      for line in output.stdoutText.split(separator: "\n") {
        let fields = line.split(separator: "\0", omittingEmptySubsequences: false)
        if fields.count == 2 { refs[String(fields[0])] = String(fields[1]) }
      }
      completion(refs)
    }
  }

  func remoteTrackingRefs(
    containing oid: String, completion: @escaping ([String]?) -> Void
  ) {
    runner.run(
      ["for-each-ref", "--contains", oid, "--format=%(refname)", "refs/remotes"], cwd: root
    ) { output in
      completion(
        output.isSuccess ? output.stdoutText.split(separator: "\n").map(String.init) : nil)
    }
  }

  private func unpushed(
    _ oids: [String], hasRemotes: Bool, completion: @escaping (Set<String>?) -> Void
  ) {
    guard hasRemotes, !oids.isEmpty else { return completion(Set(oids)) }
    runner.run(
      ["rev-list", "--stdin", "--not", "--remotes"], cwd: root,
      stdin: Data(oids.map { $0 + "\n" }.joined().utf8)
    ) { output in
      completion(
        output.isSuccess ? Set(output.stdoutText.split(separator: "\n").map(String.init)) : nil)
    }
  }
}
