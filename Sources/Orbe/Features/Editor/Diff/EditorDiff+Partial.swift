import Foundation
import OrbeEditorCore

extension EditorDiff {
  enum PartialRequest: Equatable {
    case stage(GitPartialStage)
    case unstage(GitPartialUnstage)
    case discard(GitPartialDiscard, trashesFile: Bool)
  }

  enum PartialPreparation: Equatable {
    case ready(PartialRequest)
    case notReady
    case rejected(SourceControl.FailureCause)
  }

  func preparePartial(_ action: DiffStageAction) -> PartialPreparation {
    guard usesStageGutter, !isSubmodule else {
      return .rejected(.git(.unsupportedForPartial))
    }
    guard content == .ready, !pending, appliedIsCurrent else { return .notReady }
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
    case matched(GitPartialExpectedWorktree)
    case failed(PartialPreparation)
  }

  private enum ShownIndexMatch {
    case matched(String?)
    case failed(PartialPreparation)
  }

  enum BlobMatch: Equatable {
    case matched(GitPartialExpectedBlob)
    case failed(PartialPreparation)
  }

  private func prepareUnstaged(
    _ action: DiffStageAction, files: RootFiles, isDiscard: Bool
  ) -> PartialPreparation {
    let expectedWorktree: GitPartialExpectedWorktree
    switch resolveExpectedWorktree() {
    case .matched(let expected):
      expectedWorktree = expected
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

    let selection = action.selection
    if isDiscard {
      let trashesFile = Self.discardMovesToTrash(
        expectedIndex: expectedIndex, worktree: document?.text, selection: selection)
      return .ready(
        .discard(
          GitPartialDiscard(
            path: id.path, expectedIndex: expectedIndex, expectedWorktree: expectedWorktree,
            selection: selection),
          trashesFile: trashesFile))
    }

    return .ready(
      .stage(
        GitPartialStage(
          path: id.path, expectedIndex: expectedIndex, expectedWorktree: expectedWorktree,
          selection: selection)))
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
    let originalPath = files.status?.entries[id.path]?.stagedOriginalPath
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
      return .matched(.digest(document.diskDigest))
    }
    if newSource == .some(nil) {
      return .matched(.absent)
    }
    return .failed(.rejected(.git(.unsupportedForPartial)))
  }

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
      case .layeredDocument(_, let index, _, _, _):
        return .matched(index)
      case .layeredRevisions(let spec, _):
        return .matched(spec.index)
      case .document, .documentReplacing, .revisions:
        guard !forStaged, case .some(let text) = oldSource else { return .failed(.notReady) }
        return .matched(text)
      case .none, .unavailable:
        return .failed(.notReady)
      }
    default:
      return .failed(.rejected(.git(.unsupportedForPartial)))
    }
  }

  private static func discardMovesToTrash(
    expectedIndex: GitPartialExpectedBlob, worktree: TextRope?, selection: LinePatch.Selection
  ) -> Bool {
    guard expectedIndex == .absent || expectedIndex == .intentToAdd, let worktree else {
      return false
    }
    let worktreeText = String(decoding: worktree.contiguousUnits(), as: UTF16.self)
    return LinePatch.apply(
      old: .absent, new: .present(worktreeText), selection: selection, direction: .reverse
    ).content == .absent
  }

  static func matchExpectedBlob(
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
      guard let shownText, snapshotText.utf8Equals(shownText) else {
        return .failed(.notReady)
      }
      return .matched(.blob(oid: oid))
    }
  }
}

extension DiffStageAction.Operation {
  var scmKind: SourceControl.Kind {
    switch self {
    case .stage: .stage
    case .unstage: .unstage
    case .discard: .discard
    }
  }
}
