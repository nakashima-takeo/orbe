import CryptoKit
import Darwin
import Foundation

// MARK: - 部分操作のパス検証・作業ツリー検査・原子的置換

extension GitRepo {
  /// 部分操作が受け付ける worktree 相対パスを UTF-8 バイト `/` 単位の成分へ分解する（空・NUL・`.`・`..`・`.git`（大小無視）を拒否）。
  static func splitValidPartialPath(_ relativePath: String) -> [String]? {
    guard !relativePath.isEmpty, !relativePath.utf8.contains(0) else { return nil }
    let slices = relativePath.utf8.split(
      separator: UInt8(ascii: "/"), omittingEmptySubsequences: false)
    var components: [String] = []
    components.reserveCapacity(slices.count)
    for slice in slices {
      guard let component = String(bytes: slice, encoding: .utf8),
        !component.isEmpty, component != ".", component != "..", component.lowercased() != ".git"
      else { return nil }
      components.append(component)
    }
    return components
  }

  static func isValidPartialPath(_ relativePath: String) -> Bool {
    splitValidPartialPath(relativePath) != nil
  }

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
    guard let components = splitValidPartialPath(relativePath) else {
      return .failure(.unsupportedForPartial)
    }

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
    let fileName = components[components.count - 1]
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
