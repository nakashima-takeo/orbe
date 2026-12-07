import CryptoKit
import Darwin
import Foundation

// MARK: - 部分操作の入口検査・blob 読み・作業ツリー原子的置換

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
    path: String, expectingIntentToAdd: Bool, handle: GitRunner.Handle,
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
        guard Self.emptyBlobOIDs.contains(record.oid) || expectingIntentToAdd else {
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

  // MARK: - 作業ツリーの検査と原子的置換

  func inspectWorktree(
    path: String, handle: GitRunner.Handle,
    completion: @escaping (Result<PartialWorktreeState, GitWriteFailure>) -> Void
  ) {
    let rootPath = root
    DispatchQueue.global(qos: .userInitiated).async {
      guard !handle.isCancelled else {
        return DispatchQueue.main.async { completion(.failure(.cancelled)) }
      }
      let result = Self.readWorktreeSync(root: rootPath, relativePath: path)
      DispatchQueue.main.async { completion(result) }
    }
  }

  func replaceWorktreeFileAtomically(
    path: String, bytes: Data, permissions: mode_t, handle: GitRunner.Handle,
    completion: @escaping (GitWriteFailure?) -> Void
  ) {
    let rootPath = root
    DispatchQueue.global(qos: .userInitiated).async {
      let failure = Self.writeWorktreeAtomicSync(
        root: rootPath, relativePath: path, bytes: bytes, permissions: permissions, handle: handle)
      DispatchQueue.main.async { completion(failure) }
    }
  }

  private enum ParentCheck {
    case existing(parentPath: String, fileName: String)
    case missing(parentPath: String, fileName: String)
  }

  private static func inspectParents(
    root: String, relativePath: String
  ) -> Result<ParentCheck, GitWriteFailure> {
    let components = relativePath.split(separator: "/", omittingEmptySubsequences: false)
    guard !relativePath.isEmpty,
      components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." })
    else { return .failure(.unsupportedForPartial) }

    var current = root
    var missing = false
    for component in components.dropLast() {
      current += "/" + component
      if missing { continue }
      var st = stat()
      if lstat(current, &st) == 0 {
        guard (st.st_mode & S_IFMT) == S_IFDIR else { return .failure(.unsupportedForPartial) }
      } else if errno == ENOENT || errno == ENOTDIR {
        missing = true
      } else {
        return .failure(.reason(String(cString: strerror(errno))))
      }
    }
    let fileName = String(components[components.count - 1])
    return .success(
      missing
        ? .missing(parentPath: current, fileName: fileName)
        : .existing(parentPath: current, fileName: fileName))
  }

  private static func readWorktreeSync(
    root: String, relativePath: String
  ) -> Result<PartialWorktreeState, GitWriteFailure> {
    let parentPath: String
    let fileName: String
    switch inspectParents(root: root, relativePath: relativePath) {
    case .failure(let failure): return .failure(failure)
    case .success(.missing): return .success(.absent)
    case .success(.existing(let p, let name)):
      parentPath = p
      fileName = name
    }

    let fullPath = parentPath + "/" + fileName
    var st = stat()
    if lstat(fullPath, &st) != 0 {
      let code = errno
      if code == ENOENT || code == ENOTDIR { return .success(.absent) }
      return .failure(.reason(String(cString: strerror(code))))
    }
    guard (st.st_mode & S_IFMT) == S_IFREG else { return .failure(.unsupportedForPartial) }
    return readRegularFileNoFollow(at: fullPath).map { rawBytes, mode in
      .file(rawBytes: rawBytes, digest: Data(SHA256.hash(data: rawBytes)), mode: mode)
    }
  }

  private static func readRegularFileNoFollow(
    at path: String
  ) -> Result<(Data, mode_t), GitWriteFailure> {
    let fd = Darwin.open(path, O_RDONLY | O_NOFOLLOW)
    if fd < 0 {
      let code = errno
      if code == ELOOP { return .failure(.unsupportedForPartial) }
      return .failure(.reason(String(cString: strerror(code))))
    }
    defer { close(fd) }
    var st = stat()
    guard fstat(fd, &st) == 0 else {
      return .failure(.reason(String(cString: strerror(errno))))
    }
    guard (st.st_mode & S_IFMT) == S_IFREG else { return .failure(.unsupportedForPartial) }
    var data = Data()
    var buffer = [UInt8](repeating: 0, count: 65_536)
    while true {
      let n = read(fd, &buffer, buffer.count)
      if n > 0 {
        data.append(buffer, count: n)
      } else if n == 0 {
        return .success((data, st.st_mode))
      } else if errno == EINTR {
        continue
      } else {
        return .failure(.reason(String(cString: strerror(errno))))
      }
    }
  }

  private static func writeWorktreeAtomicSync(
    root: String, relativePath: String, bytes: Data, permissions: mode_t,
    handle: GitRunner.Handle
  ) -> GitWriteFailure? {
    guard !handle.isCancelled else { return .cancelled }
    let parentPath: String
    let fileName: String
    switch inspectParents(root: root, relativePath: relativePath) {
    case .failure(let failure): return failure
    case .success(.existing(let p, let name)), .success(.missing(let p, let name)):
      parentPath = p
      fileName = name
    }
    do {
      try FileManager.default.createDirectory(
        atPath: parentPath, withIntermediateDirectories: true)
    } catch {
      return .reason(error.localizedDescription)
    }

    let destPath = parentPath + "/" + fileName
    let tempPath = parentPath + "/.orbe-partial-\(UUID().uuidString)"
    let fd = Darwin.open(tempPath, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW, 0o600)
    guard fd >= 0 else { return .reason(String(cString: strerror(errno))) }

    var renamed = false
    defer { if !renamed { unlink(tempPath) } }

    if let writeError = writeAndClose(fd: fd, bytes: bytes, permissions: permissions) {
      return writeError
    }
    guard !handle.isCancelled else { return .cancelled }
    if rename(tempPath, destPath) != 0 {
      return .reason(String(cString: strerror(errno)))
    }
    renamed = true
    return nil
  }

  private static func writeAndClose(
    fd: Int32, bytes: Data, permissions: mode_t
  ) -> GitWriteFailure? {
    let writeError: GitWriteFailure? = bytes.withUnsafeBytes { buffer in
      guard let base = buffer.baseAddress else { return nil }
      var written = 0
      while written < bytes.count {
        let n = write(fd, base.advanced(by: written), bytes.count - written)
        if n > 0 {
          written += n
        } else if n < 0, errno == EINTR {
          continue
        } else {
          return .reason(String(cString: strerror(errno)))
        }
      }
      return nil
    }
    if let writeError {
      close(fd)
      return writeError
    }
    if fchmod(fd, permissions) != 0 {
      let code = errno
      close(fd)
      return .reason(String(cString: strerror(code)))
    }
    if close(fd) != 0 {
      return .reason(String(cString: strerror(errno)))
    }
    return nil
  }
}
