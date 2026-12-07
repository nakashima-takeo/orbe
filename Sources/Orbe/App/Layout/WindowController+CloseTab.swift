import AppKit

/// タブを閉じる合流点と、人の操作のときだけ挟む確認（未保存文書・稼働中ハーネス会話）。
extension WindowController {
  /// タブを閉じる唯一の合流点。終了確定後は遮断する。
  /// `.gesture` 時は `isConfirmingClose` で多重シートを防ぎ、各シート応答後に状態を再評価する。
  func closeTab(_ tab: WorkspaceTab?, origin: TabCloseOrigin) {
    guard let tab, !isTerminatingHarness else { return }
    guard origin == .gesture else {
      performClose(tab, origin: origin)
      return
    }
    guard !isConfirmingClose else { return }
    isConfirmingClose = true
    continueGestureClose(tab, confirmedDiscardIds: [], harnessConfirmed: false)
  }

  private func continueGestureClose(
    _ tab: WorkspaceTab,
    confirmedDiscardIds: Set<ObjectIdentifier>,
    harnessConfirmed: Bool
  ) {
    guard !isTerminatingHarness, store.workspaceIndex(of: tab) != nil else {
      isConfirmingClose = false
      return
    }
    let unsaved = isLastOfGroup(tab) ? tab.group.unsavedDocuments() : []
    let unconfirmed = unsaved.filter { !confirmedDiscardIds.contains(ObjectIdentifier($0)) }
    if !unconfirmed.isEmpty {
      let nextConfirmed = confirmedDiscardIds.union(unsaved.map(ObjectIdentifier.init))
      confirmDiscard(
        unsaved,
        then: { [weak self, weak tab] in
          guard let self else { return }
          guard let tab else {
            self.isConfirmingClose = false
            return
          }
          self.continueGestureClose(
            tab, confirmedDiscardIds: nextConfirmed, harnessConfirmed: harnessConfirmed)
        },
        onCancel: { [weak self] in self?.isConfirmingClose = false }
      )
      return
    }
    if !harnessConfirmed, hasActiveOrWaitingHarnessWork(tab) {
      confirmCloseBusyHarness(
        count: 1,
        scope: .tab,
        then: { [weak self, weak tab] in
          guard let self else { return }
          guard let tab else {
            self.isConfirmingClose = false
            return
          }
          self.continueGestureClose(
            tab, confirmedDiscardIds: confirmedDiscardIds, harnessConfirmed: true)
        },
        onCancel: { [weak self] in self?.isConfirmingClose = false }
      )
      return
    }
    isConfirmingClose = false
    performClose(tab, origin: .gesture)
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
          workspaceRootPath: rootPath
        )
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
