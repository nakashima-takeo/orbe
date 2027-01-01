import Foundation
import OrbeTerminalWire
import os

extension SessionController {
  func wireTerminals() {
    terminals.onListed = { [weak self] in
      self?.reconcile(with: $0, isRemainingHost: $1)
    }
    terminals.onUnavailable = { [weak self] in self?.beginAwaitingWork() }
    terminals.onLost = { [weak self] showsNotice in
      self?.reopenLostTerminals(showsNotice: showsNotice)
    }
  }

  func whenListed(_ body: @escaping () -> Void) {
    if terminals.isListing { onFirstListed = body } else { body() }
  }

  func keep(_ tab: WorkspaceTab) {
    guard tab.activated, let body = tab.terminalBody, let index = store.workspaceIndex(of: tab)
    else { return }
    var kept = KeptTab(
      tabId: tab.id, workspaceId: workspaces[index].id, cwd: tab.cwd,
      openedByJob: tab.isJobTab ? true : nil, run: body.agent.run, requests: body.agent.raised)
    if case .live(let session, let report) = body.agentSlot {
      (kept.agent, kept.report) = (session, report)
    }
    do { body.terminal.keep(try kept.encoded()) } catch {
      Log.terminal.error(
        """
        failed to encode the state of tab \(tab.id): \(Log.errorSummary(error), privacy: .public) \
        (\(String(describing: error), privacy: .private))
        """)
    }
  }

  private func reconcile(with running: [RunningTerminal], isRemainingHost: Bool) {
    guard !isTerminatingHarness else { return }
    let receivedAt = Date()
    let listed = running.map {
      (terminal: $0, kept: KeptTab($0.kept, receivedAt: receivedAt))
    }
    tabIds.skip(past: listed.map(\.terminal.id.rawValue) + listed.compactMap(\.kept.tabId))
    let selectedId = activeTab?.id
    for (terminal, kept) in listed { reconnect(to: terminal, keptAs: kept) }
    closedBeforeConnecting = []
    if harnessRuntime.areSavedTabsKnown {
      lastExchanges.removeAll(except: store.terminalConversations)
      queuedInstructions.removeAll(
        except: Set(store.allTabs().compactMap(\.tab.queuedConversation)))
    }
    if isRemainingHost { discardInputsForEndedShells() }
    renumberWaitingTabs(avoiding: Set(running.map(\.id.rawValue)))
    startWaitingTabs()
    if activeTab?.id == selectedId {
      notify(.chromeChanged)
      scheduleHiddenWakes(for: current)
    } else {
      selectionDidChange()
    }
    beginAwaitingWork()
  }

  private func beginAwaitingWork() {
    notify(.tabsListed)
    guard let onFirstListed else { return }
    self.onFirstListed = nil
    terminals.whenCaughtUp { [weak self] in
      if self?.isTerminatingHarness == false { onFirstListed() }
    }
  }

  private func reconnect(to running: RunningTerminal, keptAs kept: KeptTab) {
    let id = kept.tabId ?? running.id.rawValue
    if closedBeforeConnecting.contains(id) { return stop(running, id: id) }
    let holder = store.allTabs().map(\.tab).first { $0.id == id }
    let mayHaveShell = holder?.terminalBody?.mayHaveShell ?? false
    let tab: WorkspaceTab
    if let holder, mayHaveShell, !holder.activated {
      tab = holder
    } else {
      if let holder, !mayHaveShell { renumber(holder) }
      let isFree = !mayHaveShell && TabIdSequence.validIds.contains(id)
      tab = addTab(for: running, keptAs: kept, id: isFree ? id : tabIds.next())
    }
    tab.reconnect(to: running, keptAs: kept)
    keep(tab)
    scheduleSave()
  }

  // 一覧を待つ間の入力は、前のシェルに宛てたもので、開き直すシェルのものではない。
  private func discardInputsForEndedShells() {
    for tab in store.allTabs().map(\.tab) where !tab.activated {
      guard let body = tab.terminalBody, body.mayHaveShell else { continue }
      body.terminal.discardHeldInputs()
    }
  }

  // 端末ホストは、動いている端末の番号での起動を拒否する。
  private func renumberWaitingTabs(avoiding ids: Set<Int>) {
    for tab in store.allTabs().map(\.tab)
    where tab.isTerminal && !tab.activated && ids.contains(tab.id) {
      renumber(tab)
    }
  }

  private func renumber(_ tab: WorkspaceTab) {
    let id = tabIds.next()
    lastEmittedTitles[id] = lastEmittedTitles.removeValue(forKey: tab.id)
    let replaced = tab.renumber(id, with: tab.isTerminal ? terminals.makeTerminal(for: id) : nil)
    if let replaced {
      notify(.terminalsReplaced([tab]))
      replaced.close()
    }
    scheduleSessionTitleSync()
    scheduleSave()
  }

  private func stop(_ running: RunningTerminal, id: Int) {
    let terminal = terminals.makeTerminal(for: id)
    terminal.reconnect(to: running)
    terminal.close()
  }

  private func addTab(
    for running: RunningTerminal, keptAs kept: KeptTab, id: Int
  ) -> WorkspaceTab {
    let index = workspaces.firstIndex { $0.id == kept.workspaceId } ?? activeWorkspace
    let ws = workspaces[index]
    let reported = running.workingDirectory
    let state = TabState(
      cwd: reported.isEmpty ? kept.cwd ?? ws.rootPath : reported, agent: nil,
      openedByJob: kept.openedByJob ?? false, explicitTitle: nil)
    let tab = makeTab(id: id, from: state, group: group(for: state.cwd, in: ws), in: ws)
    _ = store.insertTabUnselected(tab, intoWorkspaceAt: index)
    return tab
  }

  private func startWaitingTabs() {
    for ref in store.allTabs()
    where ref.tab.terminalBody?.terminal.isAwaitingStart == true {
      wakeTab(ref.tab, in: workspaces[ref.workspaceIndex])
    }
  }

  private func reopenLostTerminals(showsNotice: Bool) {
    guard !isTerminatingHarness else { return }
    let lost = store.allTabs().map(\.tab).filter { $0.terminalBody?.terminal.status == .lost }
    guard !lost.isEmpty else { return }
    let ended = lost.compactMap { $0.returnToDormant(with: terminals.makeTerminal(for: $0.id)) }
    notify(.terminalsReplaced(lost))
    ended.forEach { $0.close() }
    if lost.contains(where: { $0 === activeTab }) {
      selectionDidChange()
    } else {
      notify(.layoutChanged(awakened: nil))
      scheduleHiddenWakes(for: current)
    }
    scheduleSave()
    if showsNotice { notify(.terminalsReopened) }
  }
}
