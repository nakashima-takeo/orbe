import AppKit

/// workspace の切替・作成・改名・ディレクトリ設定・削除とアクティブ化。
/// WindowController 本体からタブ管理・復元・chrome 更新と関心を分離する。
extension WindowController {
  /// Home がちょうど 1 つあり、root が専用フォルダを指す状態へそろえ、保存を予約する。
  /// フォルダそのものの用意は UI 言語の確定を待つ（`prepareHomeFolder`）。
  func ensureHome() {
    store.ensureHome(rootPath: HomeFolder.url.path)
    scheduleSave()
  }

  /// Home のフォルダを現在の UI 言語の雛形で用意する（Orbe の操作の指示は書き直し、CLAUDE.md は無ければ作る）。
  func prepareHomeFolder() {
    HomeFolder.prepare(language: localization.language)
  }

  func switchWorkspace(to index: Int) {
    guard store.setActiveWorkspace(index) else { return }
    activateCurrent()
    scheduleSave()
  }

  /// アクティブ workspace を表示する（今の状態を描く。空ならシェルは起こさない）。workspace の切替（`switchWorkspace`）・
  /// 復元・閉じた後の MRU 繰上げが共有する。選ぶものを決めて別の workspace へ移る経路（`focus_tab`・`open_file`・
  /// `open_diff`・自動化の知らせ）は `select(_:inWorkspaceAt:inEditor:closingBrowser:)` を通る。
  func activateCurrent() {
    store.recordWorkspaceUse(current)  // 前面へ出すこと自体が利用（空でも MRU を進める）
    renderSelection()
    applyActiveWorkspaceConfig()  // 実効設定（外観＋gui.conf）は0タブでも従来どおり反映する
  }

  /// workspace を新規作成してアクティブ化し、その id を返す（name 空なら nil）。作成フォームの確定と
  /// control `create_workspace` が共用する。root は呼び手が決めて渡す。
  @discardableResult
  func createWorkspace(name: String, rootPath: String) -> UUID? {
    let trimmed = name.trimmingCharacters(in: .whitespaces)
    guard !trimmed.isEmpty else { return nil }
    store.createWorkspace(name: trimmed, rootPath: rootPath)  // 空 WS を作りアクティブ化する（`~` 展開して格納）
    // 新規 WS は「作成して開く＝作業を始める」意図。0タブ休眠のアクティブ化（自動起こしなし）と違い、
    // ここは rootPath で1シェルを明示 spawn する。cwd は格納後の `current.rootPath`（`~` 展開済み）を
    // 明示で渡す——0タブ WS の cwd 既定と同値だが、この経路の意図（root で開く）を呼び出しに残す。
    openTab(workspaceIndex: activeWorkspace, cwd: current.rootPath)
    applyActiveWorkspaceConfig()  // 新 WS は上書き無し＝global 実効へ。前 WS の上書き conf を持ち越さない
    return store.current.id  // append 直後にアクティブ化されるため current が新規 WS
  }

  func renameWorkspace(_ index: Int, to name: String) {
    guard store.renameWorkspace(index, to: name) else { return }
    if index == activeWorkspace {
      MainActor.assumeIsolated {
        browserSession.syncCurrentWorkspace(current.id, name: current.name)
      }
      refreshChrome()
    }
    scheduleSave()
  }

  /// workspace のディレクトリ設定（rootPath）を変更する。新規作成時のシェル起動 cwd と、
  /// タブタイトルの相対パス基点に使われる。`~` はホーム展開する。
  func setWorkspaceDir(_ index: Int, to path: String) {
    guard store.setWorkspaceDir(index, to: path) else { return }
    if index == activeWorkspace { refreshChrome() }  // displayTitle の相対パス基点が変わる
    syncBrowserLiveTargets()
    scheduleSave()
  }

  /// workspace を閉じる。終了確定後や `SessionStore.removalBlocker` がある場合は閉じない。
  /// `.gesture` 時は未保存文書と稼働中ハーネス会話を再評価ループで順に確認する。
  func closeWorkspace(_ index: Int, origin: TabCloseOrigin) {
    guard !isTerminatingHarness, workspaces.indices.contains(index),
      store.removalBlocker(index) == nil
    else { return }
    guard origin == .gesture else {
      performCloseWorkspace(index, origin: origin)
      return
    }
    guard !isConfirmingClose else { return }
    isConfirmingClose = true
    continueGestureCloseWorkspace(
      workspaces[index], confirmedDiscardIds: [], harnessConfirmed: false)
  }

  private func continueGestureCloseWorkspace(
    _ workspace: Workspace,
    confirmedDiscardIds: Set<ObjectIdentifier>,
    harnessConfirmed: Bool
  ) {
    guard !isTerminatingHarness,
      let index = workspaces.firstIndex(where: { $0 === workspace }),
      store.removalBlocker(index) == nil
    else {
      isConfirmingClose = false
      return
    }
    let unsaved = workspace.groups.flatMap { $0.unsavedDocuments() }
    let unconfirmed = unsaved.filter { !confirmedDiscardIds.contains(ObjectIdentifier($0)) }
    if !unconfirmed.isEmpty {
      let nextConfirmed = confirmedDiscardIds.union(unsaved.map(ObjectIdentifier.init))
      confirmDiscard(
        unsaved,
        then: { [weak self, weak workspace] in
          guard let self else { return }
          guard let workspace else {
            self.isConfirmingClose = false
            return
          }
          self.continueGestureCloseWorkspace(
            workspace, confirmedDiscardIds: nextConfirmed, harnessConfirmed: harnessConfirmed)
        },
        onCancel: { [weak self] in self?.isConfirmingClose = false }
      )
      return
    }
    let busyCount = activeOrWaitingHarnessCount(in: workspace)
    if !harnessConfirmed, busyCount > 0 {
      confirmCloseBusyHarness(
        count: busyCount,
        scope: .workspace,
        then: { [weak self, weak workspace] in
          guard let self else { return }
          guard let workspace else {
            self.isConfirmingClose = false
            return
          }
          self.continueGestureCloseWorkspace(
            workspace, confirmedDiscardIds: confirmedDiscardIds, harnessConfirmed: true)
        },
        onCancel: { [weak self] in self?.isConfirmingClose = false }
      )
      return
    }
    isConfirmingClose = false
    performCloseWorkspace(index, origin: .gesture)
  }

  private func performCloseWorkspace(_ index: Int, origin: TabCloseOrigin) {
    guard !isTerminatingHarness, workspaces.indices.contains(index) else { return }
    let ws = workspaces[index]
    let removedId = ws.id
    let removedRoot = ws.rootPath.isEmpty ? nil : ws.rootPath
    let harnessClosures: [(body: HarnessTabBody, title: String?)] = ws.tabs.compactMap { tab in
      guard let body = tab.harnessBody else { return nil }
      return (body, body.closureTitle(explicitTitle: tab.explicitTitle))
    }
    let outcome = store.closeWorkspace(index, origin: origin)
    guard outcome != .invalid else { return }
    if !harnessClosures.isEmpty {
      MainActor.assumeIsolated {
        for item in harnessClosures {
          item.body.detachForClose()
          harnessHubRegistry.beginShutdown(
            conversationId: item.body.conversationId.uuidString,
            closure: HarnessConversationClosure(
              origin: origin.sessionLogOrigin, title: item.title),
            workspaceRootPath: removedRoot
          )
        }
      }
    }
    switch outcome {
    case .invalid:
      return
    case .activeChanged:
      MainActor.assumeIsolated { browserSession.removeLocalSpace(for: removedId) }
      activateCurrent()
    case .backgroundChanged:
      MainActor.assumeIsolated { browserSession.removeLocalSpace(for: removedId) }
      refreshChrome()
    }
    reloadPalette()
    scheduleSave()
    collectCustomSoundGarbage()
  }
}
