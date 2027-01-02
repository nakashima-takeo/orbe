import Foundation
import os

extension SessionController {
  @MainActor
  func loadHomeDraftDataIfAvailable(_ body: HarnessTabBody) {
    let conversations = harnessConversationStore
    if body.pendingDraftRestoration.contains(.composer) {
      do {
        body.onChange?(.draftLoaded(try conversations.loadComposerDraft(scope: .home)))
      } catch {
        Log.harness.error(
          """
          failed to load Home composer draft: \(Log.errorSummary(error), privacy: .public) \
          (\(String(describing: error), privacy: .private))
          """)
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
        Log.harness.error(
          """
          failed to load Home stash: \(Log.errorSummary(error), privacy: .public) \
          (\(String(describing: error), privacy: .private))
          """)
      }
    }
  }

  @MainActor
  func advanceHomeTab() {
    guard let home = store.home, let index = store.homeIndex, let body = home.tab.harnessBody
    else { return }
    notify(.draftsFlushing([home.tab]))
    let next = makeHomeTab(in: workspaces[index], group: home.tab.group)
    guard let nextBody = next.harnessBody else { return }
    let conversations = harnessConversationStore
    let input = body.pendingFirstInput
    let pending = body.pendingDraftRestoration
    let scope = HarnessConversationScope.conversation(body.conversationId)
    body.stash.transfer(to: nextBody.stash, except: input?.stashSeq)
    nextBody.pendingDraftRestoration = pending
    body.pendingDraftRestoration.removeAll()
    body.storageScope = scope
    store.replaceHomeTab(with: next)
    notify(.homeAdvanced(home.tab, sending: input))
    if flushSave() {
      conversations.transferHomeOnAdvance(
        to: scope, conversationStash: body.stash.items,
        remainingHomeStash: pending.contains(.stash) ? nil : nextBody.stash.items,
        movesComposerDraft: input?.origin != .composer,
        isHomeDraftLoaded: !pending.contains(.composer))
    } else {
      conversations.removePendingComposerDraft(scope: .home)
      conversations.removePendingComposerDraft(scope: scope)
      scheduleSave()
    }
    notify(.chromeChanged)
  }

  @MainActor
  func refreshHomeDraft(isComposerEmpty: Bool) {
    guard !isTerminatingHarness, let index = store.homeIndex,
      let body = store.home?.tab.harnessBody, body.draftConfig != nil
    else { return }
    let inspection = inspectHarnessWorkspace(workspaces[index], cwd: store.home?.tab.cwd)
    let selectsAnew = body.connectFailure == nil && isComposerEmpty
    let availabilityChanged = inspection.environment != body.draftEnvironment
    body.updateDraftEnvironment(inspection.environment) { draft, failure in
      if selectsAnew { draft.adoptSelection(of: inspection.makeInitialDraft()) }
      return inspection.refreshFreshDraft(
        &draft, failure: failure, availabilityChanged: availabilityChanged)
    }
  }
}
