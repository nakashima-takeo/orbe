import AppKit
import OrbeEditorCore

/// タブを閉じる合流点と、人の操作のときだけ挟む確認（未保存の文書・未保存の Stash・稼働中のハーネス会話とジョブ・登録したジョブ）。
extension WindowController {
  /// 閉じると失われる・中断されるもの。
  struct GestureCloseState {
    let unsaved: [EditorDocument]
    let unsavedStashCount: Int
    let busyHarnessCount: Int
    let jobs: HarnessCloseGate.WorkspaceJobs
  }

  struct GestureCloseTarget {
    let scope: HarnessCloseGate.Scope
    let evaluate: () -> GestureCloseState?
    let perform: () -> Void
  }

  /// タブを閉じる唯一の合流点。終了確定後は遮断する。
  /// `.gesture` 時は `isConfirmingClose` で多重シートを防ぎ、各シート応答後に状態を再評価する。
  func closeTab(_ tab: WorkspaceTab?, origin: TabCloseOrigin) {
    guard let tab, !isTerminatingHarness else { return }
    guard origin == .gesture else {
      performClose(tab, origin: origin)
      return
    }
    beginGestureClose(
      GestureCloseTarget(
        scope: .tab,
        evaluate: { [weak self, weak tab] in
          guard let self, let tab, self.store.workspaceIndex(of: tab) != nil else { return nil }
          let unsaved = self.isLastOfGroup(tab) ? tab.group.unsavedDocuments() : []
          return GestureCloseState(
            unsaved: unsaved, unsavedStashCount: self.unsavedStashCount(in: [tab]),
            busyHarnessCount: self.hasActiveOrWaitingHarnessWork(tab) ? 1 : 0,
            jobs: HarnessCloseGate.WorkspaceJobs())
        },
        perform: { [weak self, weak tab] in
          guard let self, let tab else { return }
          self.performClose(tab, origin: .gesture)
        }
      ), closing: [tab])
  }

  /// タブ閉鎖・workspace 削除で共有する `.gesture` 確認再評価ループ。`tabs` の会話で書いている途中の文は、
  /// 失われる Stash の件数に含めるため、最初の評価の前に保存する。
  func beginGestureClose(_ target: GestureCloseTarget, closing tabs: [WorkspaceTab]) {
    guard !isConfirmingClose else { return }
    isConfirmingClose = true
    settleHarnessStashEditing(in: tabs)
    continueGestureClose(target, confirmed: GestureCloseConfirmation())
  }

  /// 確認済みの項目。
  private struct GestureCloseConfirmation {
    /// 破棄を確認した文書と、確認を出した時点の版。
    var discardVersions: [ObjectIdentifier: Int] = [:]
    var stash = false
    var busy = false

    /// まだ破棄を確認していない文書と、いまの版（確認の後に書き換わった文書も含む）。
    @MainActor
    func unconfirmed(in unsaved: [EditorDocument]) -> [(document: EditorDocument, version: Int)] {
      unsaved.filter { discardVersions[ObjectIdentifier($0)] != $0.version }
        .map { ($0, $0.version) }
    }
  }

  private func continueGestureClose(
    _ target: GestureCloseTarget,
    confirmed: GestureCloseConfirmation
  ) {
    guard !isTerminatingHarness, let state = target.evaluate() else {
      isConfirmingClose = false
      return
    }
    let proceed: (GestureCloseConfirmation) -> Void = { [weak self] in
      self?.continueGestureClose(target, confirmed: $0)
    }
    let cancel: () -> Void = { [weak self] in self?.isConfirmingClose = false }
    var next = confirmed
    let activeIds = Set(state.unsaved.map(ObjectIdentifier.init))
    next.discardVersions = next.discardVersions.filter { activeIds.contains($0.key) }

    let unconfirmed = MainActor.assumeIsolated { next.unconfirmed(in: state.unsaved) }
    if !unconfirmed.isEmpty {
      confirmDiscard(
        unconfirmed.map(\.document),
        currentUnsaved: { target.evaluate()?.unsaved },
        then: {
          MainActor.assumeIsolated {
            for (document, version) in unconfirmed {
              next.discardVersions[ObjectIdentifier(document)] = document.isDirty ? version : nil
            }
          }
          proceed(next)
        },
        onCancel: cancel
      )
    } else if !confirmed.stash, state.unsavedStashCount > 0 {
      next.stash = true
      confirmDiscardStash(
        count: state.unsavedStashCount, then: { proceed(next) }, onCancel: cancel)
    } else if !confirmed.busy, state.busyHarnessCount > 0 || !state.jobs.isEmpty {
      next.busy = true
      confirmCloseBusy(
        count: state.busyHarnessCount, jobs: state.jobs, scope: target.scope,
        then: { proceed(next) }, onCancel: cancel)
    } else {
      isConfirmingClose = false
      target.perform()
    }
  }

  /// タブが所属 workspace の中で連の最後の 1 枚か。
  private func isLastOfGroup(_ tab: WorkspaceTab) -> Bool {
    guard let ws = workspaces.first(where: { $0.tabs.contains { $0 === tab } }) else {
      return false
    }
    return !ws.tabs.contains { $0 !== tab && $0.group === tab.group }
  }

  /// `origin` を store へ素通しし、ハーネスタブは同一ターン内で同期停止開始・閉鎖記録まで完了する。
  func performClose(_ tab: WorkspaceTab, origin: TabCloseOrigin) {
    guard !isTerminatingHarness else { return }
    guard let index = store.workspaceIndex(of: tab) else { return }
    let ws = workspaces[index]
    let outcome = store.removeTab(tab, origin: origin)
    guard outcome != .notFound else { return }
    closeHarnessConversations(of: [tab], in: ws, origin: origin)
    switch outcome {
    case .notFound:
      return
    case .activeSelectionChanged:
      renderSelection()
    case .activeSelectionUnchanged:
      // 描く関数はフォーカスを当て直すので、選択も見せ方も替わらない閉鎖では呼ばない。
      endTabRenameIfDetached()
      reconcileContent()
      refreshChrome()
    }
    scheduleSave()
  }

  /// store から外したタブのハーネス会話を閉じる唯一の合流点。ジョブの会話は閉じず、タブを切り離すだけにする。切り離すと Stash の
  /// 変更が保存先へ届かなくなるため、書いている途中の文を先に保存する。
  func closeHarnessConversations(
    of tabs: [WorkspaceTab], in workspace: Workspace, origin: TabCloseOrigin
  ) {
    guard tabs.contains(where: { $0.harnessBody != nil }) else { return }
    settleHarnessStashEditing(in: tabs)
    MainActor.assumeIsolated {
      for tab in tabs {
        guard let body = tab.harnessBody else { continue }
        let conversationId = body.conversationId.uuidString
        body.detachForClose()
        if !harnessHubRegistry.isHeldByJob(conversationId: conversationId) {
          harnessHubRegistry.beginShutdown(
            conversationId: conversationId,
            closure: HarnessConversationClosure(
              origin: origin.sessionLogOrigin,
              title: body.closureTitle(explicitTitle: tab.explicitTitle)),
            workspaceRootPath: workspace.rootPath.isEmpty ? nil : workspace.rootPath,
            matchingWorkspaceId: workspace.id
          )
        }
        harnessConversationStore.discardUnsavedStash(conversationId: conversationId)
      }
      rescheduleFallbackRecoveryCheck()
    }
  }
}
