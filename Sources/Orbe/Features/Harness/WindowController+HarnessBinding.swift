import Foundation

/// 会話 DB の会話を、タブに読み込んでつなぐ。
extension WindowController {
  /// 会話を読み、つなぐ。ジョブが動かしている会話なら、ジョブのハブにつなぐ。
  @MainActor
  func loadAndBindConversation(
    body: HarnessTabBody,
    tab: WorkspaceTab?,
    workspace: Workspace?
  ) {
    guard !body.isClosed, !isTerminatingHarness else { return }
    let id = body.conversationId.uuidString
    showingLoadFailure(in: body) {
      if let hub = harnessHubRegistry.jobHub(for: id) {
        try loadStashIfDormant(body)
        body.attachHub(hub)
        return
      }
      do {
        let saved = try harnessConversationStore.loadConversation(id: id)
        try loadStashIfDormant(body)
        body.applySavedConversation(saved)
        startHarnessResumeIfNeeded(saved: saved, body: body, tab: tab, workspace: workspace)
      } catch HarnessStoreError.conversationNotFound {
        bindEmptyConversation(body: body, tab: tab, workspace: workspace)
      }
    }
  }

  /// ジョブが閉じた会話を、つなぎ直さずに、保存した内容で見せる。
  @MainActor
  func showConversationClosedByJob(_ body: HarnessTabBody) {
    guard !isTerminatingHarness else { return }
    showingLoadFailure(in: body) {
      body.applySavedConversation(
        try harnessConversationStore.loadConversation(id: body.conversationId.uuidString))
    }
  }

  /// 以後はメモリの一覧が正。再接続や読み直しで上書きしない。
  @MainActor
  private func loadStashIfDormant(_ body: HarnessTabBody) throws {
    guard body.isDormant else { return }
    body.stash.load(
      try harnessConversationStore.loadStash(conversationId: body.conversationId.uuidString))
  }

  @MainActor
  private func showingLoadFailure(in body: HarnessTabBody, _ load: () throws -> Void) {
    do { try load() } catch HarnessStoreError.corruptConversation {
      body.binding = .unavailable(.corruptConversation)
    } catch HarnessStoreError.databaseUnavailable(let reason) {
      body.binding = .unavailable(.databaseUnavailable(reason))
    } catch {
      body.binding = .unavailable(.loadFailed(error.localizedDescription))
    }
  }

  /// DB 未保存の空会話の復元。0 ターン目ドラフトで待つ。
  @MainActor
  private func bindEmptyConversation(
    body: HarnessTabBody,
    tab: WorkspaceTab?,
    workspace: Workspace?
  ) {
    let resolvedWorkspace =
      workspace ?? tab.flatMap { t in store.workspaceIndex(of: t).map { workspaces[$0] } }
    let (draft, inspection) = makeInitialDraft(for: resolvedWorkspace)
    body.applyFreshDraft(draft, environment: inspection.environment)
  }
}
