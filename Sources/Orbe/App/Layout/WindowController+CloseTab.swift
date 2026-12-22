import AppKit
import OrbeEditorCore

/// タブを閉じる合流点と、人の操作のときだけ挟む確認（未保存の文書・未保存の Stash・稼働中ハーネス会話）。
extension WindowController {
  /// 閉じると失われる・中断されるもの。
  struct GestureCloseState {
    let unsaved: [EditorDocument]
    let unsavedStashCount: Int
    let busyHarnessCount: Int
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
            busyHarnessCount: self.hasActiveOrWaitingHarnessWork(tab) ? 1 : 0)
        },
        perform: { [weak self, weak tab] in
          guard let self, let tab else { return }
          self.performClose(tab, origin: .gesture)
        }
      ))
  }

  /// タブ閉鎖・workspace 削除で共有する `.gesture` 確認再評価ループ。
  func beginGestureClose(_ target: GestureCloseTarget) {
    guard !isConfirmingClose else { return }
    isConfirmingClose = true
    settleHarnessStashEditing()
    continueGestureClose(target, confirmed: GestureCloseConfirmation())
  }

  /// 確認済みの項目。
  private struct GestureCloseConfirmation {
    /// 破棄を確認した文書と、確認を出した時点の版。
    var discardVersions: [ObjectIdentifier: Int] = [:]
    var stash = false
    var harness = false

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
    } else if !confirmed.harness, state.busyHarnessCount > 0 {
      next.harness = true
      confirmCloseBusyHarness(
        count: state.busyHarnessCount, scope: target.scope, then: { proceed(next) },
        onCancel: cancel)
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
    if statusModel.editingIndex != nil { endTabRename() }
    let ws = store.workspaceIndex(of: tab).map { workspaces[$0] }
    let workspaceId = ws?.id
    let rootPath = ws.flatMap { $0.rootPath.isEmpty ? nil : $0.rootPath }
    let closureTitle = tab.harnessBody?.closureTitle(explicitTitle: tab.explicitTitle)
    let outcome = store.removeTab(tab, origin: origin)
    guard outcome != .notFound else { return }
    if case .harness(let body) = tab.body {
      MainActor.assumeIsolated {
        body.detachForClose()
        harnessHubRegistry.beginShutdown(
          conversationId: body.conversationId.uuidString,
          closure: HarnessConversationClosure(origin: origin.sessionLogOrigin, title: closureTitle),
          workspaceRootPath: rootPath,
          matchingWorkspaceId: workspaceId
        )
        harnessConversationStore.discardUnsavedStash(
          conversationId: body.conversationId.uuidString)
        rescheduleFallbackRecoveryCheck()
      }
    }
    switch outcome {
    case .notFound:
      return
    case .activeTabsChanged:
      renderSelection()
    case .backgroundChanged:
      reconcileContent()
      refreshChrome()
    }
    reloadPalette()
    scheduleSave()
  }
}
