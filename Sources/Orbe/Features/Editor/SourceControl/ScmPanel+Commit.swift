import AppKit

extension ScmPanel {
  var commitState: ScmCommitState {
    ScmCommitState(
      staged: changes.staged.count, committable: changes.committable.count, branch: branch,
      messageIsBlank: (control.message + composition).allSatisfy(\.isWhitespace),
      isNetworking: control.isNetworking, isCommitting: control.isCommitting,
      isHeadPushed: isHeadPushed)
  }

  var syncState: ScmSyncState? {
    ScmSyncState(branch: branch, isNetworking: control.isNetworking)
  }

  func commitSnapshot() -> ScmCommitSnapshot {
    confirmComposition()
    return ScmCommitSnapshot(
      panel: self, state: commitState, seen: ownWrites.content(changes),
      rejectsCommit: ownWrites.hasFailedPartialIndexWrite,
      requiredPartials: ownWrites.pendingPartialTokens)
  }

  func commitFromMessage(andPush: Bool) {
    let snapshot = commitSnapshot()
    if andPush, snapshot.state.canCommitAndPush {
      snapshot.commitAndPush()
    } else if !andPush, snapshot.state.canCommit {
      snapshot.commit()
    } else {
      SystemBeep.ring()
    }
  }

  func pull() {
    ownWrites.record(.pull, control.pull())
  }

  func sync() {
    ownWrites.record(.pull, control.sync())
  }

  func stage(_ rows: [GitStatus.Row]) {
    ownWrites.record(.stage(rows), control.stage(rows))
  }

  func unstage(_ rows: [GitStatus.Row]) {
    ownWrites.record(.unstage(rows), control.unstage(rows))
  }

  func discard(_ content: GitDiscardContent) {
    ownWrites.record(.discard(content.rows), control.discard(content))
  }

  func stagePartial(_ request: GitPartialStage) {
    ownWrites.record(.partialStage(request.path), control.stagePartial(request))
  }

  func unstagePartial(_ request: GitPartialUnstage) {
    ownWrites.record(.partialUnstage(request.path), control.unstagePartial(request))
  }

  func discardPartial(_ request: GitPartialDiscard, trashesFile: Bool) {
    ownWrites.record(
      .partialDiscard(request.path, trashesFile: trashesFile), control.discardPartial(request))
  }

  func sourceControl(
    _ control: SourceControl, firstStepDidFinish operation: SourceControl.Operation,
    outcome: SourceControl.FirstStepOutcome
  ) {
    ownWrites.firstStepDidFinish(
      operation, outcome, status: operation.files.status, seesStatus: liveFiles != nil)
  }

  fileprivate func startCommit(
    _ content: GitCommitContent, _ start: (GitCommitContent) -> SourceControl.Operation?
  ) {
    ownWrites.record(.commit(stagingFirst: content.stagingFirst), start(content))
  }
}

@MainActor
struct ScmCommitSnapshot {
  let panel: ScmPanel
  let state: ScmCommitState
  let seen: GitCommitContent
  let rejectsCommit: Bool
  let requiredPartials: [SourceControl.PartialWriteToken]

  func commit() {
    panel.startCommit(seen) {
      panel.control.commit(
        $0, rejectingAsMismatch: rejectsCommit, requiredPartials: requiredPartials)
    }
  }

  func amend() {
    panel.startCommit(seen) {
      panel.control.amend(
        $0, rejectingAsMismatch: rejectsCommit, requiredPartials: requiredPartials)
    }
  }

  func commitAndPush() {
    panel.startCommit(seen) {
      panel.control.commitAndPush(
        $0, rejectingAsMismatch: rejectsCommit, requiredPartials: requiredPartials)
    }
  }

  func undoLastCommit() {
    panel.ownWrites.record(.undo, panel.control.undoLastCommit(seen.head))
  }
}
