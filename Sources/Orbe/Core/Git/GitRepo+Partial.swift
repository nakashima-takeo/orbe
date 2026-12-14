import Foundation
import OrbeEditorCore

// MARK: - ハンク・行単位の部分操作（ステージ・解除・破棄）

/// 期待する index / HEAD の 1 パスの版（画面に見えていた版）。
enum GitPartialExpectedBlob: Equatable {
  /// その版に存在しない（未追跡・ステージ済み削除・初回コミット前の HEAD 等）。
  case absent
  /// `git add -N`（作業ツリーに存在する intent-to-add）。
  case intentToAdd
  /// 通常ファイルの blob（OID 一致を要求）。
  case blob(oid: String)
}

/// 期待する作業ツリー 1 パスの状態（ディスク基準）。
enum GitPartialExpectedWorktree: Equatable {
  /// 作業ツリーに存在しない（削除ファイル `.D`・`MD`）。
  case absent
  /// 通常ファイルとして存在し、BOM 込み生バイト列の SHA-256 ダイジェストが一致する。
  case digest(Data)
}

struct GitPartialStage: Equatable {
  let path: String
  let expectedIndex: GitPartialExpectedBlob
  let expectedWorktree: GitPartialExpectedWorktree
  let selection: LinePatch.Selection
}

struct GitPartialUnstage: Equatable {
  let path: String
  /// rename の元パス（`HEAD` の版を引くパス）。rename でなければ nil。
  let originalPath: String?
  let expectedHead: GitPartialExpectedBlob
  let expectedIndex: GitPartialExpectedBlob
  let selection: LinePatch.Selection
}

struct GitPartialDiscard: Equatable {
  let path: String
  let expectedIndex: GitPartialExpectedBlob
  let expectedWorktree: GitPartialExpectedWorktree
  let selection: LinePatch.Selection
}

extension GitRepo {
  /// 指定したハンク・行だけを index へステージする（作業ツリー基準・原子的 CAS 更新）。
  func stagePartial(
    _ request: GitPartialStage, handle: GitRunner.Handle,
    completion: @escaping (GitWriteFailure?) -> Void
  ) {
    guard Self.isValidPartialPath(request.path) else {
      return DispatchQueue.main.async { completion(.unsupportedForPartial) }
    }
    inspectIndex(path: request.path, handle: handle) { indexResult in
      guard case .success(let indexState) = indexResult else {
        return completion(Self.extractFailure(indexResult))
      }
      guard indexState.matches(request.expectedIndex) else { return completion(.contentMismatch) }
      self.inspectWorktree(path: request.path, handle: handle) { worktreeResult in
        guard case .success(let worktreeState) = worktreeResult else {
          return completion(Self.extractFailure(worktreeResult))
        }
        guard worktreeState.matches(request.expectedWorktree) else {
          return completion(.contentMismatch)
        }
        let worktreeDecoded: DecodedText?
        switch worktreeState {
        case .absent: worktreeDecoded = nil
        case .file(let rawBytes, _, _):
          guard let decoded = DecodedText.decode(rawBytes) else {
            return completion(.unsupportedForPartial)
          }
          worktreeDecoded = decoded
        }
        self.loadIndexDecoded(indexState, handle: handle) { indexDecodedResult in
          guard case .success(let indexDecoded) = indexDecodedResult else {
            return completion(Self.extractFailure(indexDecodedResult))
          }
          let synthesized = Self.synthesize(
            old: indexDecoded, new: worktreeDecoded, selection: request.selection,
            direction: .forward)
          guard synthesized.changed else { return completion(nil) }
          let plan = StagePlan(
            path: request.path, indexState: indexState, worktreeState: worktreeState,
            target: synthesized.target)
          self.commitStagedTarget(plan, handle: handle, completion: completion)
        }
      }
    }
  }

  /// 指定したハンク・行だけのステージを解除する（HEAD と index 基準・原子的 CAS 更新）。
  func unstagePartial(
    _ request: GitPartialUnstage, handle: GitRunner.Handle,
    completion: @escaping (GitWriteFailure?) -> Void
  ) {
    guard Self.isValidPartialPath(request.path),
      request.originalPath.map(Self.isValidPartialPath) ?? true
    else {
      return DispatchQueue.main.async { completion(.unsupportedForPartial) }
    }
    inspectIndex(path: request.path, handle: handle) { indexResult in
      guard case .success(let indexState) = indexResult else {
        return completion(Self.extractFailure(indexResult))
      }
      guard indexState.matches(request.expectedIndex) else { return completion(.contentMismatch) }
      let headPath = request.originalPath ?? request.path
      self.inspectHead(path: headPath, handle: handle) { headResult in
        guard case .success(let headState) = headResult else {
          return completion(Self.extractFailure(headResult))
        }
        guard headState.matches(request.expectedHead) else { return completion(.contentMismatch) }
        self.loadHeadDecoded(headState, handle: handle) { headDecodedResult in
          guard case .success(let headDecoded) = headDecodedResult else {
            return completion(Self.extractFailure(headDecodedResult))
          }
          self.loadIndexDecoded(indexState, handle: handle) { indexDecodedResult in
            guard case .success(let indexDecoded) = indexDecodedResult else {
              return completion(Self.extractFailure(indexDecodedResult))
            }
            let synthesized = Self.synthesize(
              old: headDecoded, new: indexDecoded, selection: request.selection,
              direction: .reverse)
            guard synthesized.changed else { return completion(nil) }
            self.commitUnstagedTarget(
              indexState: indexState, headState: headState, target: synthesized.target,
              handle: handle, completion: completion)
          }
        }
      }
    }
  }

  /// 指定したハンク・行だけの作業ツリー変更を破棄する（直前再照合・権限保持の原子的置換／全行未追跡はゴミ箱移動）。
  func discardPartial(
    _ request: GitPartialDiscard, handle: GitRunner.Handle,
    completion: @escaping (GitWriteFailure?) -> Void
  ) {
    guard Self.isValidPartialPath(request.path) else {
      return DispatchQueue.main.async { completion(.unsupportedForPartial) }
    }
    inspectIndex(path: request.path, handle: handle) { indexResult in
      guard case .success(let indexState) = indexResult else {
        return completion(Self.extractFailure(indexResult))
      }
      guard indexState.matches(request.expectedIndex) else { return completion(.contentMismatch) }
      self.inspectWorktree(path: request.path, handle: handle) { worktreeResult in
        guard case .success(let worktreeState) = worktreeResult else {
          return completion(Self.extractFailure(worktreeResult))
        }
        guard worktreeState.matches(request.expectedWorktree) else {
          return completion(.contentMismatch)
        }
        let worktreeDecoded: DecodedText?
        switch worktreeState {
        case .absent: worktreeDecoded = nil
        case .file(let rawBytes, _, _):
          guard let decoded = DecodedText.decode(rawBytes) else {
            return completion(.unsupportedForPartial)
          }
          worktreeDecoded = decoded
        }
        self.loadIndexDecoded(indexState, handle: handle) { indexDecodedResult in
          guard case .success(let indexDecoded) = indexDecodedResult else {
            return completion(Self.extractFailure(indexDecodedResult))
          }
          let synthesized = Self.synthesize(
            old: indexDecoded, new: worktreeDecoded, selection: request.selection,
            direction: .reverse)
          guard synthesized.changed else { return completion(nil) }
          let plan = DiscardPlan(request: request, target: synthesized.target)
          self.applyDiscardedTarget(plan, handle: handle, completion: completion)
        }
      }
    }
  }

  // MARK: - 合成結果の反映

  private struct StagePlan {
    let path: String
    let indexState: PartialIndexState
    let worktreeState: PartialWorktreeState
    let target: PartialSynthesized
  }

  private struct DiscardPlan {
    let request: GitPartialDiscard
    let target: PartialSynthesized
  }

  private func commitStagedTarget(
    _ plan: StagePlan, handle: GitRunner.Handle, completion: @escaping (GitWriteFailure?) -> Void
  ) {
    switch plan.target {
    case .absent:
      guard case .blob(let mode, let oldOid, let indexPath) = plan.indexState else {
        return completion(nil)
      }
      let patch = GitBinaryPatch.encode(
        path: indexPath, operation: .delete(mode: mode, oldOid: oldOid))
      applyBinaryPatch(patch, handle: handle, completion: completion)
    case .present(let bytes):
      resolvePathAndModeForStage(
        path: plan.path, indexState: plan.indexState, worktreeState: plan.worktreeState,
        handle: handle
      ) { resolved in
        guard case .success(let info) = resolved else {
          return completion(Self.extractFailure(resolved))
        }
        let crlfReferenceOid: String? =
          if case .blob(_, let oid, _) = plan.indexState { oid } else { nil }
        let write = IndexBlobWrite(
          normalizedPath: info.path, mode: info.mode, indexState: plan.indexState,
          crlfReferenceOid: crlfReferenceOid, targetWorktreeBytes: bytes)
        self.writeIndexBlobAndPatch(write, handle: handle, completion: completion)
      }
    }
  }

  private func commitUnstagedTarget(
    indexState: PartialIndexState, headState: PartialHeadState, target: PartialSynthesized,
    handle: GitRunner.Handle, completion: @escaping (GitWriteFailure?) -> Void
  ) {
    switch target {
    case .absent:
      guard case .blob(let mode, let oldOid, let indexPath) = indexState else {
        return completion(nil)
      }
      let patch = GitBinaryPatch.encode(
        path: indexPath, operation: .delete(mode: mode, oldOid: oldOid))
      applyBinaryPatch(patch, handle: handle, completion: completion)
    case .present(let bytes):
      let normalizedPath: String
      let mode: String
      let crlfReferenceOid: String?
      switch indexState {
      case .blob(let indexMode, let indexOid, let indexPath):
        normalizedPath = indexPath
        mode = indexMode
        crlfReferenceOid = indexOid
      case .intentToAdd(let indexMode, _, let indexPath):
        normalizedPath = indexPath
        mode = indexMode
        crlfReferenceOid = if case .blob(_, let headOid, _) = headState { headOid } else { nil }
      case .absent:
        guard case .blob(let headMode, let headOid, let treePath) = headState else {
          return completion(.contentMismatch)
        }
        normalizedPath = treePath
        mode = headMode
        crlfReferenceOid = headOid
      }
      let write = IndexBlobWrite(
        normalizedPath: normalizedPath, mode: mode, indexState: indexState,
        crlfReferenceOid: crlfReferenceOid, targetWorktreeBytes: bytes)
      writeIndexBlobAndPatch(write, handle: handle, completion: completion)
    }
  }

  private func applyDiscardedTarget(
    _ plan: DiscardPlan, handle: GitRunner.Handle, completion: @escaping (GitWriteFailure?) -> Void
  ) {
    let request = plan.request
    // smudge 完了後の直前再照合（index と作業ツリーの双方が変わっていないことを確認）。
    inspectIndex(path: request.path, handle: handle) { latestIndexResult in
      guard case .success(let latestIndex) = latestIndexResult else {
        return completion(Self.extractFailure(latestIndexResult))
      }
      guard latestIndex.matches(request.expectedIndex) else {
        return completion(.contentMismatch)
      }
      self.inspectWorktree(path: request.path, handle: handle) { latestWorktreeResult in
        guard case .success(let latestWorktree) = latestWorktreeResult else {
          return completion(Self.extractFailure(latestWorktreeResult))
        }
        guard latestWorktree.matches(request.expectedWorktree) else {
          return completion(.contentMismatch)
        }
        switch plan.target {
        case .absent:
          if case .intentToAdd(let mode, let oid, let indexPath) = latestIndex {
            let patch = GitBinaryPatch.encode(
              path: indexPath, operation: .delete(mode: mode, oldOid: oid))
            self.applyBinaryPatch(patch, handle: handle) { failure in
              if let failure { return completion(failure) }
              self.moveToTrash({ [request.path] }, handle: handle, completion: completion)
            }
          } else {
            self.moveToTrash({ [request.path] }, handle: handle, completion: completion)
          }
        case .present(let bytes):
          let permissions = Self.discardPermissions(
            indexState: latestIndex, worktreeState: latestWorktree)
          self.replaceWorktreeFileAtomically(
            path: request.path, bytes: bytes, permissions: permissions, handle: handle,
            completion: completion)
        }
      }
    }
  }

  // MARK: - BOM 属性分離・純粋合成

  struct DecodedText {
    let body: String
    let hasBOM: Bool
    let rawBytes: Data

    static let bom = Data([0xEF, 0xBB, 0xBF])

    static func decode(_ rawBytes: Data) -> DecodedText? {
      let hasBOM = rawBytes.starts(with: bom)
      let slice = hasBOM ? rawBytes.dropFirst(bom.count) : rawBytes[...]
      guard let body = String(bytes: slice, encoding: .utf8) else { return nil }
      return DecodedText(body: body, hasBOM: hasBOM, rawBytes: rawBytes)
    }
  }

  enum PartialSynthesized {
    case absent
    case present(Data)
  }

  static func synthesize(
    old: DecodedText?, new: DecodedText?, selection: LinePatch.Selection,
    direction: LinePatch.Direction
  ) -> (target: PartialSynthesized, changed: Bool) {
    let oldContent: LinePatch.Content = old.map { .present($0.body) } ?? .absent
    let newContent: LinePatch.Content = new.map { .present($0.body) } ?? .absent
    let patched = LinePatch.apply(
      old: oldContent, new: newContent, selection: selection, direction: direction)
    let base = direction == .forward ? old : new
    guard patched.changed else {
      return (base.map { .present($0.rawBytes) } ?? .absent, false)
    }
    let baseBytes = base?.rawBytes
    switch patched.content {
    case .absent:
      return (.absent, baseBytes != nil)
    case .present(let resultBody):
      let hasBOM = resolveResultBOM(
        old: old, new: new, resultBody: resultBody, selection: selection, direction: direction)
      let bytes = (hasBOM ? DecodedText.bom : Data()) + Data(resultBody.utf8)
      return (.present(bytes), baseBytes != bytes)
    }
  }

  private static func resolveResultBOM(
    old: DecodedText?, new: DecodedText?, resultBody: String, selection: LinePatch.Selection,
    direction: LinePatch.Direction
  ) -> Bool {
    switch (old, new) {
    case (let old?, nil): return old.hasBOM
    case (nil, let new?): return new.hasBOM
    case (let old?, let new?):
      if old.hasBOM == new.hasBOM { return old.hasBOM }
      let base = direction == .forward ? old : new
      let other = direction == .forward ? new : old
      if old.body.isEmpty || new.body.isEmpty {
        if resultBody.utf8.elementsEqual(other.body.utf8) { return other.hasBOM }
        let touchedFirstLine =
          old.body.isEmpty
          ? (new.body.utf8.first != 0x0A && selection.newLines.contains(0))
          : (old.body.utf8.first != 0x0A && selection.oldLines.contains(0))
        return touchedFirstLine ? other.hasBOM : base.hasBOM
      }
      let hunks = LineDiff.hunks(old: old.body, new: new.body, limit: .edits(10_000))
      let touchedFirstLine = hunks.contains { hunk in
        (hunk.oldLines.contains(0) && selection.oldLines.contains(0))
          || (hunk.newLines.contains(0) && selection.newLines.contains(0))
      }
      return touchedFirstLine ? other.hasBOM : base.hasBOM
    case (nil, nil):
      return false
    }
  }

  private static func discardPermissions(
    indexState: PartialIndexState, worktreeState: PartialWorktreeState
  ) -> mode_t {
    if case .file(_, _, let mode) = worktreeState {
      return mode & 0o777
    }
    if case .blob(let indexMode, _, _) = indexState, indexMode == "100755" {
      return 0o755
    }
    return 0o644
  }

  static func extractFailure<T>(_ result: Result<T, GitWriteFailure>) -> GitWriteFailure? {
    if case .failure(let failure) = result { return failure }
    return nil
  }
}
