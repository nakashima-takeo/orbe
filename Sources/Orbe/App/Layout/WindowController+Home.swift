import AppKit

extension WindowController {
  func makeHomeTab(in workspace: Workspace, group: TabGroup) -> WorkspaceTab {
    weak var weakTab: WorkspaceTab?
    let tab = WorkspaceTab(
      id: session.tabIds.next(), harnessConversationId: UUID(), cwd: HomeFolder.url.path,
      group: group,
      binding: .dormant, storageScope: .home,
      rebind: { [weak self, weak workspace] body in
        guard let self, !isTerminatingHarness else { return }
        loadHomeDraftDataIfAvailable(body, tab: weakTab)
        bindEmptyConversation(body: body, tab: nil, workspace: workspace)
      })
    weakTab = tab
    _ = wire(tab)
    MainActor.assumeIsolated {
      harnessHost(of: tab)?.streamModel?.home = HomeScreenModel(tips: homeTips)
    }
    return tab
  }

  @MainActor
  private func loadHomeDraftDataIfAvailable(_ body: HarnessTabBody, tab: WorkspaceTab?) {
    if body.pendingDraftRestoration.contains(.composer),
      let composer = tab.flatMap(harnessHost(of:))?.streamModel?.composer
    {
      do {
        if let draft = try harnessConversationStore.loadComposerDraft(scope: .home) {
          composer.loadPersistedDraft(draft)
        }
        body.pendingDraftRestoration.remove(.composer)
      } catch {
        NSLog("%@", "[harness] failed to load Home composer draft: \(error)")
      }
    }
    if body.pendingDraftRestoration.contains(.stash), harnessConversationStore.isAvailable {
      do {
        let saved = try harnessConversationStore.loadStash(scope: .home)
        let hasAdditions = !body.stash.items.isEmpty
        guard body.stash.restoreKeepingAdditions(saved) else { return }
        body.pendingDraftRestoration.remove(.stash)
        if hasAdditions {
          harnessConversationStore.saveStash(body.stash.items, scope: .home)
        }
      } catch {
        NSLog("%@", "[harness] failed to load Home stash: \(error)")
      }
    }
  }

  @MainActor
  func advanceHomeTab() {
    guard let home = store.home, let index = store.homeIndex, let body = home.tab.harnessBody,
      let stream = harnessHost(of: home.tab)?.streamModel
    else { return }
    let animated =
      stream === shownHomeStream && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    if model.harnessStashPopover?.tabId == home.tab.id { dismissPalette() }
    let next = makeHomeTab(in: workspaces[index], group: home.tab.group)
    guard let nextBody = next.harnessBody else { return }
    let input = body.pendingFirstInput
    body.stash.transfer(to: nextBody.stash, except: input?.stashSeq)
    let movedDraft = input?.origin == .composer ? nil : stream.flushComposerDraftForPersistence()
    let pending = body.pendingDraftRestoration
    nextBody.pendingDraftRestoration = pending
    body.pendingDraftRestoration.removeAll()
    body.storageScope = .conversation(body.conversationId)
    store.replaceHomeTab(with: next)
    if session.flushSave() {
      harnessConversationStore.transferHomeOnAdvance(
        toConversationId: body.conversationId, conversationStash: body.stash.items,
        remainingHomeStash: pending.contains(.stash) ? nil : nextBody.stash.items,
        movedComposerDraft: movedDraft, clearHomeDraft: !pending.contains(.composer))
    } else {
      harnessConversationStore.removePendingComposerDraft(scope: .home)
      session.scheduleSave()
    }
    let tabId = home.tab.id
    if animated { statusModel.arrival = StatusRowModel.Arrival(tabId: tabId) }
    stream.leaveHome(sending: input, animated: animated) { [weak self] in
      if self?.statusModel.arrival?.tabId == tabId { self?.statusModel.arrival = nil }
    }
    refreshChrome()
  }

  func syncHomeScreen() {
    MainActor.assumeIsolated {
      var shown: HarnessStreamModel?
      if case .tab(let tab) = presentation, let stream = harnessHost(of: tab)?.streamModel,
        stream.home != nil
      {
        shown = stream
      }
      guard shown !== shownHomeStream else { return }
      shownHomeStream?.home?.hide()
      shownHomeStream?.finishLeavingHome()
      shownHomeStream = shown
      guard let home = shown?.home else { return }
      let wasShown = home.hasBeenShown
      home.show(changesTip: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
      if wasShown { scheduleHomeDraftRefresh() }
    }
  }

  func refreshShownHomeDraft() {
    MainActor.assumeIsolated {
      if shownHomeStream?.home?.isPresented == true { scheduleHomeDraftRefresh() }
    }
  }

  @MainActor
  private func scheduleHomeDraftRefresh() {
    DispatchQueue.main.async { [weak self] in self?.refreshHomeDraft() }
  }

  @MainActor
  private func refreshHomeDraft() {
    guard !isTerminatingHarness, let index = store.homeIndex,
      let tab = store.home?.tab, let body = tab.harnessBody, body.draftConfig != nil,
      let composer = harnessHost(of: tab)?.streamModel?.composer
    else { return }
    let inspection = inspectHarnessWorkspace(workspaces[index])
    let selectsAnew =
      body.connectFailure == nil && composer.draft.isEmpty && !composer.isComposing
    let availabilityChanged = inspection.environment != body.draftEnvironment
    body.updateDraftEnvironment(inspection.environment) { draft, failure in
      if selectsAnew { draft.adoptSelection(of: inspection.makeInitialDraft()) }
      return inspection.refreshFreshDraft(
        &draft, failure: failure, availabilityChanged: availabilityChanged)
    }
  }
}
