import Foundation

extension SessionController {
  func wireStashPersistence(of body: HarnessTabBody) {
    MainActor.assumeIsolated {
      let conversationStore = harnessRuntime.conversationStore
      body.stash.onChange = { [weak body, weak conversationStore] items in
        guard let body, !body.pendingDraftRestoration.contains(.stash) else { return }
        conversationStore?.saveStash(items, scope: body.storageScope)
      }
      body.stash.moveFromComposer = { [weak body, weak conversationStore] items in
        guard let body, let conversationStore, conversationStore.isAvailable else { return true }
        guard !body.pendingDraftRestoration.contains(.stash) else { return false }
        return conversationStore.moveComposerDraftToStash(
          items, scope: body.storageScope,
          clearDraft: !body.pendingDraftRestoration.contains(.composer))
      }
    }
  }

  @MainActor
  func saveComposerDraft(_ text: String?, of body: HarnessTabBody) {
    guard !body.isClosed, !body.pendingDraftRestoration.contains(.composer) else { return }
    harnessRuntime.conversationStore.scheduleComposerDraftSave(text, scope: body.storageScope)
  }
}
