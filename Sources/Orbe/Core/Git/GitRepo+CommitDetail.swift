import Foundation

// MARK: - コミット詳細

/// 手元の git から 1 コミットについて読んだ詳細。
struct GitCommitDetail: Equatable {
  struct File: Equatable {
    let path: String
    let originalPath: String?
    let status: GitStatus.Change
    let counts: GitLineCounts
    let isBinary: Bool
  }

  let oid: String
  let subject: String
  let body: String
  let author: String
  let authoredAt: Date?
  /// 生のコミットオブジェクト（`git cat-file commit`）の `parent` ヘッダ列（浅いクローンでも削られない）。
  let parents: [String]
  let files: [File]
  let totalAdded: Int
  let totalDeleted: Int

  var firstParent: String? { parents.first }
  var isMerge: Bool { parents.count >= 2 }
}

/// コミット詳細を取得できなかった理由。
enum GitCommitDetailFailure: Error, Equatable {
  case commitMissing
  case shallowParentMissing
  case parentMissing
  case failed
}

extension GitRepo {
  /// コミット `oid` の詳細（メタデータ・真の親 OID 列・1 つ目の親との変更ファイル一覧と行数）を読む。
  ///
  /// 親の判定は `git log %P` ではなく `git cat-file commit` の生ヘッダから行い、浅いクローンの境界コミットを
  /// 初回コミットと誤認しないようにする。
  func commitDetail(
    _ oid: String, handle: GitRunner.Handle,
    completion: @escaping (Result<GitCommitDetail, GitCommitDetailFailure>) -> Void
  ) {
    guard !handle.isCancelled else { return }
    runner.run(
      ["cat-file", "commit", "--end-of-options", oid], cwd: root, handle: handle,
      transform: { $0.isSuccess ? Self.rawCommitParents(from: $0.stdout) : nil },
      completion: { rawParents in
        guard !handle.isCancelled else { return }
        guard let rawParents else {
          self.checkObjectMissing("\(oid)^{commit}", handle: handle) { missing in
            guard !handle.isCancelled else { return }
            completion(.failure(missing ? .commitMissing : .failed))
          }
          return
        }
        self.readCommitMetadata(
          oid: oid, rawParents: rawParents, handle: handle, completion: completion)
      })
  }

  /// コミット `oid` のメッセージの全文（題と本文。末尾の改行は除く）。読めなければ nil。
  func commitMessage(_ oid: String, completion: @escaping (String?) -> Void) {
    runner.run(
      [
        "log", "-n", "1", "--no-walk", "--no-color", "--no-show-signature", "--encoding=UTF-8",
        "--format=%B", "--end-of-options", oid, "--",
      ], cwd: root
    ) { output in
      completion(
        output.isSuccess
          ? GitRunner.lossyUTF8(Self.droppingTrailingNewlines(output.stdout)) : nil)
    }
  }

  private func readCommitMetadata(
    oid: String, rawParents: [String], handle: GitRunner.Handle,
    completion: @escaping (Result<GitCommitDetail, GitCommitDetailFailure>) -> Void
  ) {
    guard !handle.isCancelled else { return }
    runner.run(
      [
        "log", "-n", "1", "--no-walk", "--no-color", "--no-show-signature", "--encoding=UTF-8",
        "-z", "--format=%an%x00%at%x00%s%x00%b", "--end-of-options", oid, "--",
      ], cwd: root, handle: handle,
      transform: { $0.isSuccess ? Self.parseCommitMetadata($0.stdout) : nil },
      completion: { metadata in
        guard !handle.isCancelled else { return }
        guard let metadata else { return completion(.failure(.failed)) }
        self.readCommitDiffTree(
          oid: oid, rawParents: rawParents, metadata: metadata, handle: handle,
          completion: completion)
      })
  }

  private func readCommitDiffTree(
    oid: String, rawParents: [String], metadata: CommitMetadata, handle: GitRunner.Handle,
    completion: @escaping (Result<GitCommitDetail, GitCommitDetailFailure>) -> Void
  ) {
    guard !handle.isCancelled else { return }
    var args = [
      "diff-tree", "-r", "-z", "--no-commit-id", "--no-ext-diff", "--no-textconv",
      "--no-color", "--no-relative", "--ignore-submodules=none",
      "--diff-algorithm=myers", "-M", "--raw", "--numstat",
    ]
    if let firstParent = rawParents.first {
      args += ["--end-of-options", firstParent, oid, "--"]
    } else {
      args += ["--root", "--end-of-options", oid, "--"]
    }
    runner.run(
      args, cwd: root, handle: handle,
      transform: { output -> DiffTreeRead in
        guard output.isSuccess else { return .processFailed }
        guard let files = Self.parseCommitDiffTree(output.stdout) else { return .parseFailed }
        let added = files.reduce(0) { $0 + $1.counts.added }
        let deleted = files.reduce(0) { $0 + $1.counts.deleted }
        return .loaded(
          GitCommitDetail(
            oid: oid, subject: metadata.subject, body: metadata.body, author: metadata.author,
            authoredAt: metadata.authoredAt, parents: rawParents, files: files,
            totalAdded: added, totalDeleted: deleted))
      },
      completion: { read in
        guard !handle.isCancelled else { return }
        switch read {
        case .loaded(let detail):
          completion(.success(detail))
        case .parseFailed:
          completion(.failure(.failed))
        case .processFailed:
          guard let firstParent = rawParents.first else { return completion(.failure(.failed)) }
          self.checkObjectMissing("\(firstParent)^{tree}", handle: handle) { missing in
            guard !handle.isCancelled else { return }
            guard missing else { return completion(.failure(.failed)) }
            completion(
              .failure(self.isShallowBoundary(oid) ? .shallowParentMissing : .parentMissing))
          }
        }
      })
  }

  private func checkObjectMissing(
    _ spec: String, handle: GitRunner.Handle, completion: @escaping (Bool) -> Void
  ) {
    guard !handle.isCancelled else { return }
    runner.run(
      ["cat-file", "--batch-check"], cwd: root, stdin: Data((spec + "\n").utf8),
      environment: ["GIT_NO_LAZY_FETCH": "1"], handle: handle,
      transform: { output in
        guard output.isSuccess else { return false }
        let line = output.stdoutText.trimmingCharacters(in: .newlines)
        return line.hasSuffix(" missing")
      },
      completion: { missing in
        guard !handle.isCancelled else { return }
        completion(missing)
      })
  }

  private enum DiffTreeRead {
    case loaded(GitCommitDetail)
    case processFailed
    case parseFailed
  }

  private struct CommitMetadata {
    let author: String
    let authoredAt: Date?
    let subject: String
    let body: String
  }

  /// 生コミットオブジェクトのヘッダ（最初の空行より前）から `parent <sha>` を順に集める。
  static func rawCommitParents(from data: Data) -> [String] {
    var parents: [String] = []
    let prefix = Array("parent ".utf8)
    var offset = data.startIndex
    while offset < data.endIndex {
      let lineEnd = data[offset...].firstIndex(of: 0x0A) ?? data.endIndex
      let line = data[offset..<lineEnd]
      if line.isEmpty { break }
      if line.starts(with: prefix) {
        let oid = String(bytes: line.dropFirst(prefix.count), encoding: .utf8)?
          .trimmingCharacters(in: .whitespacesAndNewlines)
        if let oid, !oid.isEmpty { parents.append(oid) }
      }
      if lineEnd == data.endIndex { break }
      offset = data.index(after: lineEnd)
    }
    return parents
  }

  private static func parseCommitMetadata(_ data: Data) -> CommitMetadata? {
    let fields = data.split(separator: 0, omittingEmptySubsequences: false)
    guard fields.count >= 4 else { return nil }
    return CommitMetadata(
      author: GitRunner.lossyUTF8(fields[0]),
      authoredAt: String(bytes: fields[1], encoding: .utf8)
        .flatMap(TimeInterval.init).map(Date.init(timeIntervalSince1970:)),
      subject: GitRunner.lossyUTF8(fields[2]),
      body: GitRunner.lossyUTF8(droppingTrailingNewlines(fields[3])))
  }

  private static func droppingTrailingNewlines(_ data: Data) -> Data {
    guard let last = data.lastIndex(where: { $0 != 0x0A && $0 != 0x0D }) else { return Data() }
    return data[...last]
  }

  /// `diff-tree -r -z -M --raw --numstat` の出力を解析してファイル一覧へ結合する。
  static func parseCommitDiffTree(_ data: Data) -> [GitCommitDetail.File]? {
    guard !data.isEmpty else { return [] }
    var tokens = data.split(separator: 0, omittingEmptySubsequences: false)[...]
    if tokens.last?.isEmpty == true { tokens = tokens.dropLast() }
    guard let rawEntries = parseRawEntries(&tokens),
      let numstats = parseNumstat(tokens)
    else { return nil }
    return combine(rawEntries: rawEntries, numstats: numstats)
  }

  private struct RawEntry {
    let path: String
    let originalPath: String?
    let status: GitStatus.Change
  }

  private struct NumstatKey: Hashable {
    let path: String
    let originalPath: String?
  }

  private static func parseRawEntries(_ tokens: inout ArraySlice<Data>) -> [RawEntry]? {
    var entries: [RawEntry] = []
    while let header = tokens.first, header.first == UInt8(ascii: ":") {
      _ = tokens.popFirst()
      let fields = header.split(separator: UInt8(ascii: " "))
      guard fields.count == 5, let statusByte = fields[4].first else { return nil }
      let status = commitStatus(from: statusByte)
      let hasOriginal = statusByte == UInt8(ascii: "R") || statusByte == UInt8(ascii: "C")
      if hasOriginal {
        guard let originalBytes = tokens.popFirst(), let pathBytes = tokens.popFirst() else {
          return nil
        }
        if let original = String(bytes: originalBytes, encoding: .utf8),
          let path = String(bytes: pathBytes, encoding: .utf8)
        {
          entries.append(RawEntry(path: path, originalPath: original, status: status))
        }
      } else {
        guard let pathBytes = tokens.popFirst() else { return nil }
        if let path = String(bytes: pathBytes, encoding: .utf8) {
          entries.append(RawEntry(path: path, originalPath: nil, status: status))
        }
      }
    }
    return entries
  }

  private static func combine(
    rawEntries: [RawEntry], numstats: [NumstatFile]
  ) -> [GitCommitDetail.File] {
    var statsByKey: [NumstatKey: (counts: GitLineCounts, isBinary: Bool)] = [:]
    for item in numstats {
      guard let path = item.path else { continue }
      let key = NumstatKey(path: path, originalPath: item.originalPath)
      if let existing = statsByKey[key] {
        statsByKey[key] = (
          counts: GitLineCounts(
            added: existing.counts.added + item.counts.added,
            deleted: existing.counts.deleted + item.counts.deleted),
          isBinary: existing.isBinary && item.isBinary
        )
      } else {
        statsByKey[key] = (counts: item.counts, isBinary: item.isBinary)
      }
    }
    return rawEntries.map { entry in
      let key = NumstatKey(path: entry.path, originalPath: entry.originalPath)
      let stats = statsByKey[key]
      return GitCommitDetail.File(
        path: entry.path, originalPath: entry.originalPath, status: entry.status,
        counts: stats?.counts ?? GitLineCounts(added: 0, deleted: 0),
        isBinary: stats?.isBinary ?? false)
    }
  }

  private static func commitStatus(from byte: UInt8) -> GitStatus.Change {
    switch byte {
    case UInt8(ascii: "A"): .added
    case UInt8(ascii: "D"): .deleted
    case UInt8(ascii: "R"): .renamed
    case UInt8(ascii: "C"): .copied
    case UInt8(ascii: "T"): .typeChanged
    case UInt8(ascii: "U"): .unmerged
    default: .modified
    }
  }
}
