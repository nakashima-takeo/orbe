import AppKit
import OrbeEditorCore

/// タブを閉じる合流点と、人の操作のときだけ挟む確認（未保存文書・稼働中ハーネス会話）。
extension WindowController {
  struct GestureCloseTarget {
    let scope: HarnessCloseGate.Scope
    let evaluate: () -> (unsaved: [EditorDocument], busyHarnessCount: Int)?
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
          return (unsaved, self.hasActiveOrWaitingHarnessWork(tab) ? 1 : 0)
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
    continueGestureClose(target, confirmedDiscardVersions: [:], harnessConfirmed: false)
  }

  private func continueGestureClose(
    _ target: GestureCloseTarget,
    confirmedDiscardVersions: [ObjectIdentifier: Int],
    harnessConfirmed: Bool
  ) {
    guard !isTerminatingHarness, let state = target.evaluate() else {
      isConfirmingClose = false
      return
    }
    let (activeConfirmed, unconfirmed, presentedVersions) = MainActor.assumeIsolated {
      let activeIds = Set(state.unsaved.map(ObjectIdentifier.init))
      let active = confirmedDiscardVersions.filter { activeIds.contains($0.key) }
      let pending = state.unsaved.filter { active[ObjectIdentifier($0)] != $0.version }
      let versions = Dictionary(
        uniqueKeysWithValues: pending.map { (ObjectIdentifier($0), $0.version) })
      return (active, pending, versions)
    }
    if !unconfirmed.isEmpty {
      confirmDiscard(
        unconfirmed,
        currentUnsaved: { target.evaluate()?.unsaved },
        then: { [weak self] in
          guard let self else { return }
          let nextConfirmed = MainActor.assumeIsolated {
            var next = activeConfirmed
            for doc in unconfirmed {
              let id = ObjectIdentifier(doc)
              if doc.isDirty, let version = presentedVersions[id] {
                next[id] = version
              } else {
                next.removeValue(forKey: id)
              }
            }
            return next
          }
          self.continueGestureClose(
            target, confirmedDiscardVersions: nextConfirmed, harnessConfirmed: harnessConfirmed)
        },
        onCancel: { [weak self] in self?.isConfirmingClose = false }
      )
      return
    }
    if !harnessConfirmed, state.busyHarnessCount > 0 {
      confirmCloseBusyHarness(
        count: state.busyHarnessCount,
        scope: target.scope,
        then: { [weak self] in
          guard let self else { return }
          self.continueGestureClose(
            target, confirmedDiscardVersions: activeConfirmed, harnessConfirmed: true)
        },
        onCancel: { [weak self] in self?.isConfirmingClose = false }
      )
      return
    }
    isConfirmingClose = false
    target.perform()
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
        rescheduleFallbackRecoveryCheck()
      }
    }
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
    reloadPalette()
    scheduleSave()
  }
}
