import Darwin
import Foundation

// MARK: - 部分操作の index / HEAD 検査と blob 読み

extension GitRepo {
  enum PartialIndexState {
    case absent
    case intentToAdd(mode: String, oid: String, indexPath: String)
    case blob(mode: String, oid: String, indexPath: String)

    func matches(_ expected: GitPartialExpectedBlob) -> Bool {
      switch (self, expected) {
      case (.absent, .absent): true
      case (.intentToAdd, .intentToAdd): true
      case (.blob(_, let oid, _), .blob(let expectedOid)): oid == expectedOid
      default: false
      }
    }
  }

  enum PartialHeadState {
    case absent
    case blob(mode: String, oid: String, treePath: String)

    func matches(_ expected: GitPartialExpectedBlob) -> Bool {
      switch (self, expected) {
      case (.absent, .absent): true
      case (.blob(_, let oid, _), .blob(let expectedOid)): oid == expectedOid
      default: false
      }
    }
  }

  enum PartialWorktreeState {
    case absent
    case file(rawBytes: Data, digest: Data, mode: mode_t)

    func matches(_ expected: GitPartialExpectedWorktree) -> Bool {
      switch (self, expected) {
      case (.absent, .absent): true
      case (.file(_, let digest, _), .digest(let expectedDigest)): digest == expectedDigest
      default: false
      }
    }
  }

  private static let regularFileModes: Set<String> = ["100644", "100755"]

  // MARK: - index / HEAD 検査

  func inspectIndex(
    path: String, handle: GitRunner.Handle,
    completion: @escaping (Result<PartialIndexState, GitWriteFailure>) -> Void
  ) {
    runner.run(
      ["ls-files", "-s", "-z", "--", ":(literal)" + path], cwd: root, handle: handle
    ) { [self] output in
      if let failure = GitWriteFailure.of(output) { return completion(.failure(failure)) }
      switch Self.parseSingleIndexRecord(output.stdout, matching: path) {
      case .failure(let failure):
        return completion(.failure(failure))
      case .success(nil):
        return completion(.success(.absent))
      case .success(let record?):
        guard Self.emptyBlobOIDs.contains(record.oid) else {
          return completion(
            .success(.blob(mode: record.mode, oid: record.oid, indexPath: record.path)))
        }
        runner.run(
          ["diff-files", "-z", "--name-only", "--diff-filter=A", "--", ":(literal)" + record.path],
          cwd: root, handle: handle
        ) { diff in
          if let failure = GitWriteFailure.of(diff) { return completion(.failure(failure)) }
          let addedPaths = Set(
            diff.stdout.split(separator: 0).compactMap { String(bytes: $0, encoding: .utf8) })
          if addedPaths.contains(record.path) {
            completion(
              .success(.intentToAdd(mode: record.mode, oid: record.oid, indexPath: record.path)))
          } else {
            completion(
              .success(.blob(mode: record.mode, oid: record.oid, indexPath: record.path)))
          }
        }
      }
    }
  }

  private struct RawIndexRecord {
    let mode: String
    let oid: String
    let path: String
  }

  private static func parseSingleIndexRecord(
    _ stdout: Data, matching path: String
  ) -> Result<RawIndexRecord?, GitWriteFailure> {
    var stageZero: RawIndexRecord?
    for record in stdout.split(separator: 0) {
      // `<mode> <oid> <stage>\t<path>`
      guard let line = String(bytes: record, encoding: .utf8),
        let tab = line.firstIndex(of: "\t")
      else { continue }
      let recordPath = String(line[line.index(after: tab)...])
      guard recordPath == path else { continue }
      let fields = line[..<tab].split(separator: " ")
      guard fields.count == 3 else { continue }
      if fields[2] != "0" { return .failure(.conflictsRemain) }
      let mode = String(fields[0])
      guard regularFileModes.contains(mode) else { return .failure(.unsupportedForPartial) }
      stageZero = RawIndexRecord(mode: mode, oid: String(fields[1]), path: recordPath)
    }
    return .success(stageZero)
  }

  func inspectHead(
    path: String, handle: GitRunner.Handle,
    completion: @escaping (Result<PartialHeadState, GitWriteFailure>) -> Void
  ) {
    runner.run(
      ["ls-tree", "-z", "--full-tree", "HEAD", "--", ":(literal)" + path], cwd: root,
      handle: handle
    ) { [self] output in
      if output.ending == .cancelled { return completion(.failure(.cancelled)) }
      guard output.isSuccess else {
        return probeUnbornHead(originalError: output, handle: handle, completion: completion)
      }
      completion(Self.parseHeadTreeRecord(output.stdout, matching: path))
    }
  }

  private func probeUnbornHead(
    originalError: GitRunner.Output, handle: GitRunner.Handle,
    completion: @escaping (Result<PartialHeadState, GitWriteFailure>) -> Void
  ) {
    runner.run(["rev-parse", "-q", "--verify", "HEAD"], cwd: root, handle: handle) { probe in
      if probe.ending == .cancelled { return completion(.failure(.cancelled)) }
      if probe.exited && probe.status == 1 { return completion(.success(.absent)) }
      completion(.failure(.reason(GitRepo.failureReason(of: originalError))))
    }
  }

  private static func parseHeadTreeRecord(
    _ stdout: Data, matching path: String
  ) -> Result<PartialHeadState, GitWriteFailure> {
    for record in stdout.split(separator: 0) {
      // `<mode> <type> <oid>\t<path>`
      guard let line = String(bytes: record, encoding: .utf8),
        let tab = line.firstIndex(of: "\t")
      else { continue }
      let treePath = String(line[line.index(after: tab)...])
      guard treePath == path else { continue }
      let fields = line[..<tab].split(separator: " ")
      guard fields.count == 3 else { return .failure(.unsupportedForPartial) }
      if fields[1] == "tree" { return .success(.absent) }
      guard fields[1] == "blob", regularFileModes.contains(String(fields[0])) else {
        return .failure(.unsupportedForPartial)
      }
      return .success(.blob(mode: String(fields[0]), oid: String(fields[2]), treePath: treePath))
    }
    return .success(.absent)
  }

  // MARK: - 版の作業ツリー姿取得

  func loadIndexDecoded(
    _ indexState: PartialIndexState, handle: GitRunner.Handle,
    completion: @escaping (Result<DecodedText?, GitWriteFailure>) -> Void
  ) {
    switch indexState {
    case .absent, .intentToAdd:
      completion(.success(nil))
    case .blob(_, let oid, let indexPath):
      fetchDecodedBlob(oid: oid, path: indexPath, handle: handle, completion: completion)
    }
  }

  func loadHeadDecoded(
    _ headState: PartialHeadState, handle: GitRunner.Handle,
    completion: @escaping (Result<DecodedText?, GitWriteFailure>) -> Void
  ) {
    switch headState {
    case .absent:
      completion(.success(nil))
    case .blob(_, let oid, let treePath):
      fetchDecodedBlob(oid: oid, path: treePath, handle: handle, completion: completion)
    }
  }

  private func fetchDecodedBlob(
    oid: String, path: String, handle: GitRunner.Handle,
    completion: @escaping (Result<DecodedText?, GitWriteFailure>) -> Void
  ) {
    runner.run(
      ["cat-file", "--filters", "--path=" + path, oid], cwd: root, handle: handle
    ) { output in
      if let failure = GitWriteFailure.of(output) { return completion(.failure(failure)) }
      guard let decoded = DecodedText.decode(output.stdout) else {
        return completion(.failure(.unsupportedForPartial))
      }
      completion(.success(decoded))
    }
  }
}
