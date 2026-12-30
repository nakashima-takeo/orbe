import AppKit

extension WindowController {
  func homeDidAdvance(
    from tab: WorkspaceTab, sending input: HarnessHumanInput?, needsDraftSave: Bool
  ) {
    MainActor.assumeIsolated {
      guard let body = tab.harnessBody, let stream = harnessHost(of: tab)?.streamModel
      else { return }
      if needsDraftSave {
        session.saveComposerDraft(
          HarnessComposerModel.storableDraft(stream.composer.draft), of: body)
      }
      let animated =
        stream === shownHomeStream && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
      if model.harnessStashPopover?.tabId == tab.id { dismissPalette() }
      let tabId = tab.id
      if animated { statusModel.arrival = StatusRowModel.Arrival(tabId: tabId) }
      stream.leaveHome(sending: input, animated: animated) { [weak self] in
        if self?.statusModel.arrival?.tabId == tabId { self?.statusModel.arrival = nil }
      }
    }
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
