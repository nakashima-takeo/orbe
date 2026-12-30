import Foundation

extension SessionController {
  @MainActor
  func loadHomeDraftDataIfAvailable(_ body: HarnessTabBody) {
    let conversations = harnessConversationStore
    if body.pendingDraftRestoration.contains(.composer) {
      do {
        body.onChange?(.draftLoaded(try conversations.loadComposerDraft(scope: .home)))
      } catch {
        NSLog("%@", "[harness] failed to load Home composer draft: \(error)")
      }
    }
    if body.pendingDraftRestoration.contains(.stash), conversations.isAvailable {
      do {
        let saved = try conversations.loadStash(scope: .home)
        let hasAdditions = !body.stash.items.isEmpty
        guard body.stash.restoreKeepingAdditions(saved) else { return }
        body.pendingDraftRestoration.remove(.stash)
        if hasAdditions {
          conversations.saveStash(body.stash.items, scope: .home)
        }
      } catch {
        NSLog("%@", "[harness] failed to load Home stash: \(error)")
      }
    }
  }

  @MainActor
  func advanceHomeTab() {
    guard let home = store.home, let index = store.homeIndex, let body = home.tab.harnessBody
    else { return }
    onChange?(.draftsFlushing([home.tab]))
    let next = makeHomeTab(in: workspaces[index], group: home.tab.group)
    guard let nextBody = next.harnessBody else { return }
    let conversations = harnessConversationStore
    let input = body.pendingFirstInput
    let pending = body.pendingDraftRestoration
    let keepsDraft = input?.origin != .composer
    let movedDraft = Result {
      try keepsDraft && !pending.contains(.composer)
        ? conversations.loadComposerDraft(scope: .home) : nil
    }
    body.stash.transfer(to: nextBody.stash, except: input?.stashSeq)
    nextBody.pendingDraftRestoration = pending
    body.pendingDraftRestoration.removeAll()
    body.storageScope = .conversation(body.conversationId)
    store.replaceHomeTab(with: next)
    var needsDraftSave = false
    if flushSave(), case .success(let movedDraft) = movedDraft {
      conversations.transferHomeOnAdvance(
        toConversationId: body.conversationId, conversationStash: body.stash.items,
        remainingHomeStash: pending.contains(.stash) ? nil : nextBody.stash.items,
        movedComposerDraft: movedDraft, clearHomeDraft: !pending.contains(.composer))
      needsDraftSave = keepsDraft && pending.contains(.composer)
    } else {
      conversations.removePendingComposerDraft(scope: .home)
      scheduleSave()
    }
    onChange?(.homeAdvanced(home.tab, sending: input, needsDraftSave: needsDraftSave))
    onChange?(.chromeChanged)
  }

  @MainActor
  func refreshHomeDraft(isComposerEmpty: Bool) {
    guard !isTerminatingHarness, let index = store.homeIndex,
      let body = store.home?.tab.harnessBody, body.draftConfig != nil
    else { return }
    let inspection = inspectHarnessWorkspace(workspaces[index])
    let selectsAnew = body.connectFailure == nil && isComposerEmpty
    let availabilityChanged = inspection.environment != body.draftEnvironment
    body.updateDraftEnvironment(inspection.environment) { draft, failure in
      if selectsAnew { draft.adoptSelection(of: inspection.makeInitialDraft()) }
      return inspection.refreshFreshDraft(
        &draft, failure: failure, availabilityChanged: availabilityChanged)
    }
  }
}
