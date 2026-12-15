import Darwin
import Foundation

// MARK: - 部分操作の index 格納（正規化・has_crlf_in_index・CAS バイナリパッチ適用）

extension GitRepo {
  private static let crlfBytes = Data([0x0D, 0x0A])

  struct StagePathAndMode {
    let path: String
    let mode: String
  }

  struct IndexBlobWrite {
    let normalizedPath: String
    let mode: String
    let indexState: PartialIndexState
    let crlfReferenceOid: String?
    let targetWorktreeBytes: Data
  }

  func resolvePathAndModeForStage(
    path: String, indexState: PartialIndexState, worktreeState: PartialWorktreeState,
    handle: GitRunner.Handle,
    completion: @escaping (Result<StagePathAndMode, GitWriteFailure>) -> Void
  ) {
    switch indexState {
    case .blob(let mode, _, let indexPath), .intentToAdd(let mode, _, let indexPath):
      completion(.success(StagePathAndMode(path: indexPath, mode: mode)))
    case .absent:
      resolveUntrackedNormalizedPath(path, handle: handle) { pathResult in
        guard case .success(let normalizedPath) = pathResult else {
          return completion(.failure(Self.extractFailure(pathResult) ?? .contentMismatch))
        }
        self.resolveUntrackedMode(worktreeState, handle: handle) { modeResult in
          guard case .success(let mode) = modeResult else {
            return completion(.failure(Self.extractFailure(modeResult) ?? .contentMismatch))
          }
          completion(.success(StagePathAndMode(path: normalizedPath, mode: mode)))
        }
      }
    }
  }

  private func resolveUntrackedNormalizedPath(
    _ path: String, handle: GitRunner.Handle,
    completion: @escaping (Result<String, GitWriteFailure>) -> Void
  ) {
    guard path.utf8.contains(where: { $0 >= 0x80 }) else {
      return completion(.success(path))
    }
    readBoolConfig("core.precomposeunicode", defaultValue: true, handle: handle) { result in
      completion(result.map { $0 ? Self.precomposeUTF8Mac(path) : path })
    }
  }

  /// macOS の git（`compat/precompose_utf8.c`）と同一の `libiconv`（`UTF-8-MAC` → `UTF-8`）で
  /// UTF-8 バイト `/` 区切りの成分ごとに正規化する。4 バイト絵文字等で `iconv` が変換失敗した成分のみ元成分を保つ。
  static func precomposeUTF8Mac(_ path: String) -> String {
    guard !path.isEmpty else { return path }
    guard let cd = iconv_open("UTF-8", "UTF-8-MAC"), cd != iconv_t(bitPattern: -1) else {
      return path
    }
    defer { iconv_close(cd) }

    let components = path.utf8.split(
      separator: UInt8(ascii: "/"), omittingEmptySubsequences: false)
    var result: [UInt8] = []
    result.reserveCapacity(path.utf8.count)
    for (index, component) in components.enumerated() {
      if index > 0 { result.append(UInt8(ascii: "/")) }
      guard component.contains(where: { $0 >= 0x80 }) else {
        result.append(contentsOf: component)
        continue
      }
      if let converted = precomposeUTF8MacComponent(component, descriptor: cd) {
        result.append(contentsOf: converted)
      } else {
        result.append(contentsOf: component)
      }
      _ = iconv(cd, nil, nil, nil, nil)
    }
    return String(bytes: result, encoding: .utf8) ?? path
  }

  private static func precomposeUTF8MacComponent(
    _ component: Substring.UTF8View, descriptor cd: iconv_t
  ) -> [UInt8]? {
    var input = component.map { CChar(bitPattern: $0) }
    var output = [CChar](repeating: 0, count: max(input.count * 2, 32))
    var inOffset = 0
    var outOffset = 0

    while inOffset < input.count {
      var inLeft = input.count - inOffset
      var outLeft = output.count - outOffset
      let status: Int = input.withUnsafeMutableBufferPointer { inBuf in
        output.withUnsafeMutableBufferPointer { outBuf in
          var inPtr = inBuf.baseAddress?.advanced(by: inOffset)
          var outPtr = outBuf.baseAddress?.advanced(by: outOffset)
          let rc = iconv(cd, &inPtr, &inLeft, &outPtr, &outLeft)
          if let base = inBuf.baseAddress, let ptr = inPtr {
            inOffset = base.distance(to: ptr)
          }
          if let base = outBuf.baseAddress, let ptr = outPtr {
            outOffset = base.distance(to: ptr)
          }
          return rc
        }
      }
      if status == Int(bitPattern: ~0) {
        if errno == E2BIG {
          output.append(contentsOf: repeatElement(0, count: output.count))
          continue
        }
        return nil
      }
    }
    return output.prefix(outOffset).map { UInt8(bitPattern: $0) }
  }

  private func resolveUntrackedMode(
    _ worktreeState: PartialWorktreeState, handle: GitRunner.Handle,
    completion: @escaping (Result<String, GitWriteFailure>) -> Void
  ) {
    guard case .file(_, _, let stMode) = worktreeState, (stMode & S_IXUSR) != 0 else {
      return completion(.success("100644"))
    }
    readBoolConfig("core.filemode", defaultValue: true, handle: handle) { result in
      completion(result.map { $0 ? "100755" : "100644" })
    }
  }

  private func readBoolConfig(
    _ key: String, defaultValue: Bool, handle: GitRunner.Handle,
    completion: @escaping (Result<Bool, GitWriteFailure>) -> Void
  ) {
    runner.run(
      ["config", "--type=bool", "--default=\(defaultValue ? "true" : "false")", key],
      cwd: root, handle: handle
    ) { output in
      if let failure = GitWriteFailure.of(output) { return completion(.failure(failure)) }
      let value = output.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines)
      completion(.success(value == "true"))
    }
  }

  func writeIndexBlobAndPatch(
    _ write: IndexBlobWrite, handle: GitRunner.Handle,
    completion: @escaping (GitWriteFailure?) -> Void
  ) {
    shouldBypassFiltersForCRLFInIndex(write, handle: handle) { decision in
      guard case .success(let bypassFilters) = decision else {
        return completion(Self.extractFailure(decision))
      }
      let args =
        bypassFilters
        ? ["hash-object", "-w", "--stdin", "--no-filters"]
        : ["hash-object", "-w", "--stdin", "--path=" + write.normalizedPath]
      let target = write.targetWorktreeBytes
      self.runner.run(args, cwd: self.root, stdin: target, handle: handle) { hashed in
        if let failure = GitWriteFailure.of(hashed) { return completion(failure) }
        let newOid = hashed.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines)
        self.runner.run(["cat-file", "blob", newOid], cwd: self.root, handle: handle) { raw in
          if let failure = GitWriteFailure.of(raw) { return completion(failure) }
          let operation: GitBinaryPatch.Operation
          switch write.indexState {
          case .absent:
            operation = .create(mode: write.mode, newOid: newOid, newRawBytes: raw.stdout)
          case .blob(_, let oldOid, _), .intentToAdd(_, let oldOid, _):
            operation = .modify(
              mode: write.mode, oldOid: oldOid, newOid: newOid, newRawBytes: raw.stdout)
          }
          let patch = GitBinaryPatch.encode(path: write.normalizedPath, operation: operation)
          self.applyBinaryPatch(patch, handle: handle, completion: completion)
        }
      }
    }
  }

  /// 書き換え前の現在 index（ステージ済み削除・`git add -N` の部分解除時は復活元 HEAD）に生 CRLF が格納されているとき、
  /// `git add` の `has_crlf_in_index` と同じく無変換（`--no-filters`）にすべきかを判定する。
  private func shouldBypassFiltersForCRLFInIndex(
    _ write: IndexBlobWrite, handle: GitRunner.Handle,
    completion: @escaping (Result<Bool, GitWriteFailure>) -> Void
  ) {
    guard write.targetWorktreeBytes.range(of: Self.crlfBytes) != nil,
      let referenceOid = write.crlfReferenceOid
    else { return completion(.success(false)) }

    runner.run(["cat-file", "blob", referenceOid], cwd: root, handle: handle) { [self] raw in
      if let failure = GitWriteFailure.of(raw) { return completion(.failure(failure)) }
      guard raw.stdout.range(of: Self.crlfBytes) != nil else {
        return completion(.success(false))
      }
      runner.run(
        [
          "check-attr", "-z", "--stdin", "filter", "ident", "working-tree-encoding", "text", "eol",
          "crlf",
        ],
        cwd: root, stdin: Data((write.normalizedPath + "\0").utf8), handle: handle
      ) { attrOut in
        if let failure = GitWriteFailure.of(attrOut) { return completion(.failure(failure)) }
        completion(.success(Self.attributesAllowHasCRLFInIndex(attrOut.stdout)))
      }
    }
  }

  static func attributesAllowHasCRLFInIndex(_ checkAttrZOutput: Data) -> Bool {
    let trimmed =
      checkAttrZOutput.last == 0 ? checkAttrZOutput.dropLast() : checkAttrZOutput[...]
    let fields = trimmed.split(separator: 0, omittingEmptySubsequences: false)
    guard fields.count.isMultiple(of: 3) else { return false }
    var values: [String: String] = [:]
    for i in stride(from: 0, to: fields.count, by: 3) {
      guard let name = String(bytes: fields[i + 1], encoding: .utf8),
        let value = String(bytes: fields[i + 2], encoding: .utf8)
      else { continue }
      values[name] = value
    }
    let isNone: (String) -> Bool = {
      guard let value = values[$0] else { return false }
      return value == "unspecified" || value == "unset"
    }
    guard isNone("filter"), isNone("ident"), isNone("working-tree-encoding") else { return false }
    if values["text"] == "auto" || (values["text"] == "unspecified" && values["crlf"] == "auto") {
      return true
    }
    return values["text"] == "unspecified" && isNone("eol") && isNone("crlf")
  }

  func applyBinaryPatch(
    _ patch: Data, handle: GitRunner.Handle, completion: @escaping (GitWriteFailure?) -> Void
  ) {
    runner.run(
      ["apply", "--cached", "-p1", "--whitespace=nowarn"], cwd: root, stdin: patch, handle: handle
    ) { completion(GitBinaryPatch.classifyApplyFailure($0)) }
  }
}
