import Foundation
import OrbeEditorCore

/// 差分の部分操作（ハンク・行単位のステージ・解除・破棄）の期待値構築・3 分類ガード・ゴミ箱判定。
extension EditorDiff {
  /// 実行準備が整った部分操作の要求。
  enum PartialRequest: Equatable {
    case stage(GitPartialStage)
    case unstage(GitPartialUnstage)
    case discard(GitPartialDiscard, trashesFile: Bool)
  }

  /// 部分操作の実行前検査と期待値構築の結果。
  enum PartialPreparation: Equatable {
    case ready(PartialRequest)
    /// まだ準備中または画面表示と版の整合が追いついていない。
    case notReady
    /// 失敗の札へ流す拒否理由。
    case rejected(SourceControl.FailureCause)
  }

  /// 操作 `action` に対する期待スナップショットを構築し、未保存・外部変更ガードとゴミ箱判定を行う。
  func preparePartial(_ action: DiffStageAction) -> PartialPreparation {
    guard usesStageGutter, !source.isSubmodule else {
      return .rejected(.git(.unsupportedForPartial))
    }
    guard content == .ready, !pending, let appliedPlan, appliedPlan == buildRowPlan() else {
      return .notReady
    }
    let files = RootFiles.shared(for: id.root)
    switch action.operation {
    case .stage:
      guard action.bucket == .unstaged else { return .rejected(.git(.unsupportedForPartial)) }
      return prepareUnstaged(action, files: files, isDiscard: false)
    case .discard:
      guard action.bucket == .unstaged else { return .rejected(.git(.unsupportedForPartial)) }
      return prepareUnstaged(action, files: files, isDiscard: true)
    case .unstage:
      guard action.bucket == .staged else { return .rejected(.git(.unsupportedForPartial)) }
      return prepareStaged(action, files: files)
    }
  }

  private enum WorktreeMatch {
    case matched(GitPartialExpectedWorktree, text: String?)
    case failed(PartialPreparation)
  }

  private enum ShownIndexMatch {
    case matched(String?)
    case failed(PartialPreparation)
  }

  private enum BlobMatch {
    case matched(GitPartialExpectedBlob)
    case failed(PartialPreparation)
  }

  private func prepareUnstaged(
    _ action: DiffStageAction, files: RootFiles, isDiscard: Bool
  ) -> PartialPreparation {
    let expectedWorktree: GitPartialExpectedWorktree
    let worktreeText: String?
    switch resolveExpectedWorktree() {
    case .matched(let expected, let text):
      expectedWorktree = expected
      worktreeText = text
    case .failed(let failure):
      return failure
    }

    let shownIndex: String?
    switch resolveShownIndex(forStaged: false) {
    case .matched(let text): shownIndex = text
    case .failed(let failure): return failure
    }

    let expectedIndex: GitPartialExpectedBlob
    switch Self.matchExpectedBlob(
      snapshot: files.versionSnapshot(of: RootFiles.Version(path: id.path, revision: .index)),
      shownText: shownIndex, allowsIntentToAdd: true)
    {
    case .matched(let blob): expectedIndex = blob
    case .failed(let failure): return failure
    }

    if isDiscard {
      let trashesFile = Self.discardMovesToTrash(
        expectedIndex: expectedIndex, worktreeText: worktreeText, selection: action.selection)
      return .ready(
        .discard(
          GitPartialDiscard(
            path: id.path, expectedIndex: expectedIndex, expectedWorktree: expectedWorktree,
            selection: action.selection),
          trashesFile: trashesFile))
    }

    return .ready(
      .stage(
        GitPartialStage(
          path: id.path, expectedIndex: expectedIndex, expectedWorktree: expectedWorktree,
          selection: action.selection)))
  }

  private func prepareStaged(
    _ action: DiffStageAction, files: RootFiles
  ) -> PartialPreparation {
    let shownIndex: String?
    switch resolveShownIndex(forStaged: true) {
    case .matched(let text): shownIndex = text
    case .failed(let failure): return failure
    }

    guard case .some(let shownHead) = oldSource else { return .notReady }
    let originalPath: String? =
      if let entry = files.status?.entries[id.path],
        entry.staged == .renamed || entry.staged == .copied
      {
        entry.originalPath
      } else {
        nil
      }
    let headPath = originalPath ?? id.path

    let expectedHead: GitPartialExpectedBlob
    switch Self.matchExpectedBlob(
      snapshot: files.versionSnapshot(of: RootFiles.Version(path: headPath, revision: .head)),
      shownText: shownHead, allowsIntentToAdd: false)
    {
    case .matched(let blob): expectedHead = blob
    case .failed(let failure): return failure
    }

    let expectedIndex: GitPartialExpectedBlob
    switch Self.matchExpectedBlob(
      snapshot: files.versionSnapshot(of: RootFiles.Version(path: id.path, revision: .index)),
      shownText: shownIndex, allowsIntentToAdd: true)
    {
    case .matched(let blob): expectedIndex = blob
    case .failed(let failure): return failure
    }

    return .ready(
      .unstage(
        GitPartialUnstage(
          path: id.path, originalPath: originalPath, expectedHead: expectedHead,
          expectedIndex: expectedIndex, selection: action.selection)))
  }

  /// 未ステージ操作の作業ツリー期待値を構築する（`isDiskChanged` を `isDirty` より先に判定）。
  private func resolveExpectedWorktree() -> WorktreeMatch {
    if let document {
      if document.isDiskChanged {
        return .failed(
          .rejected(document.isDirty ? .diskChangedForPartial : .git(.unsupportedForPartial)))
      }
      if document.isDirty {
        return .failed(.rejected(.unsavedForPartial))
      }
      guard document.hunksAreCurrent else { return .failed(.notReady) }
      let text = String(decoding: document.text.contiguousUnits(), as: UTF16.self)
      return .matched(.digest(document.diskDigest), text: text)
    }
    if newSource == .some(nil) {
      return .matched(.absent, text: nil)
    }
    return .failed(.rejected(.git(.unsupportedForPartial)))
  }

  /// 画面表示中の index 本文を取得する。
  private func resolveShownIndex(forStaged: Bool) -> ShownIndexMatch {
    switch (forStaged, id.kind) {
    case (false, .workingTree):
      guard case .some(let text) = oldSource else { return .failed(.notReady) }
      return .matched(text)
    case (true, .staged):
      guard case .some(let text) = newSource else { return .failed(.notReady) }
      return .matched(text)
    case (_, .allChanges):
      switch resolved {
      case .layeredDocument(_, let index, _, _):
        return .matched(index)
      case .layeredRevisions(let spec, _):
        return .matched(spec.index)
      case .document, .documentReplacing, .revisions:
        guard !forStaged, case .some(let text) = oldSource else { return .failed(.notReady) }
        return .matched(text)
      case .none:
        return .failed(.notReady)
      }
    default:
      return .failed(.rejected(.git(.unsupportedForPartial)))
    }
  }

  /// 未追跡・`git add -N` の部分破棄がゴミ箱移動になるかを u7 `LinePatch.apply` と同一判定で決める。
  private static func discardMovesToTrash(
    expectedIndex: GitPartialExpectedBlob, worktreeText: String?, selection: LinePatch.Selection
  ) -> Bool {
    guard expectedIndex == .absent || expectedIndex == .intentToAdd, let worktreeText else {
      return false
    }
    return LinePatch.apply(
      old: .absent, new: .present(worktreeText), selection: selection, direction: .reverse
    ).content == .absent
  }

  private static func matchExpectedBlob(
    snapshot: RootFiles.VersionSnapshot?, shownText: String?, allowsIntentToAdd: Bool
  ) -> BlobMatch {
    guard let snapshot else { return .failed(.notReady) }
    switch snapshot {
    case .unsupported:
      return .failed(.rejected(.git(.unsupportedForPartial)))
    case .absent:
      guard shownText == nil else { return .failed(.notReady) }
      return .matched(.absent)
    case .intentToAdd:
      guard allowsIntentToAdd else { return .failed(.rejected(.git(.unsupportedForPartial))) }
      guard shownText == nil else { return .failed(.notReady) }
      return .matched(.intentToAdd)
    case .text(let snapshotText, let oid):
      guard let shownText, snapshotText.utf8.elementsEqual(shownText.utf8) else {
        return .failed(.notReady)
      }
      return .matched(.blob(oid: oid))
    }
  }
}

extension DiffStageAction.Operation {
  /// 失敗の札・実行中の札へ写すソース管理操作の種別。
  var scmKind: SourceControl.Kind {
    switch self {
    case .stage: .stage
    case .unstage: .unstage
    case .discard: .discard
    }
  }
}
