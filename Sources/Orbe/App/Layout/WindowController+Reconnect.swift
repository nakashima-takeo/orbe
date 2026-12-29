import AppKit
import OrbeTerminalWire

struct KeptTab: Encodable, Equatable {
  private enum CodingKeys: String, CodingKey {
    case tabId = "tab"
    case workspaceId = "workspace"
    case cwd, openedByJob, agent, report
  }

  var tabId: Int?
  var workspaceId: UUID?
  var cwd: String?
  var openedByJob: Bool?
  var agent: AgentSession?
  var report: AgentReport?

  var agentSlot: AgentSlot { agent.map { .live(session: $0, report: report) } ?? AgentSlot.none }

  func encoded(within limit: Int = ScreenMessage.keptLimit) throws -> Data {
    var fitting = self
    while true {
      let data = try JSONEncoder().encode(fitting)
      guard data.count > limit, fitting.shorten() else { return data }
    }
  }

  // 失うと困るものほど後に削る。会話の ID は、開き直したときの再開に使う。
  private mutating func shorten() -> Bool {
    if let message = report?.message {
      let text = String(message.text.prefix(message.text.count / 2))
      report?.message = text.isEmpty ? nil : AgentMessage(text: text, source: message.source)
    } else if report != nil {
      report = nil
    } else if cwd != nil {
      cwd = nil
    } else if agent != nil {
      agent = nil
    } else {
      return false
    }
    return true
  }
}

extension KeptTab {
  init(_ data: Data?, receivedAt: Date = Date()) {
    self = data.flatMap { try? JSONDecoder().decode(Self.self, from: $0) } ?? KeptTab()
    agent = agent.flatMap { AgentSession.isValidCommand($0.command) ? $0 : nil }
    report = report?.validated(receivedAt: receivedAt)
  }
}

extension KeptTab: Decodable {
  init(from decoder: any Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    tabId = (try? values.decode(Int.self, forKey: .tabId))
      .flatMap { TabIdSequence.validIds.contains($0) ? $0 : nil }
    workspaceId = try? values.decode(UUID.self, forKey: .workspaceId)
    cwd = try? values.decode(String.self, forKey: .cwd)
    openedByJob = try? values.decode(Bool.self, forKey: .openedByJob)
    agent = try? values.decode(AgentSession.self, forKey: .agent)
    report = try? values.decode(AgentReport.self, forKey: .report)
  }
}

extension WindowController {
  func whenListed(_ body: @escaping () -> Void) {
    if terminals.isListing { onFirstListed = body } else { body() }
  }

  func reconcile(with running: [RunningTerminal], isRemainingHost: Bool) {
    guard !isTerminatingHarness else { return }
    let receivedAt = Date()
    let listed = running.map {
      (terminal: $0, kept: KeptTab($0.kept, receivedAt: receivedAt))
    }
    tabIds.skip(past: listed.map(\.terminal.id.rawValue) + listed.compactMap(\.kept.tabId))
    let selectedId = current.selectedTab?.id
    for (terminal, kept) in listed { reconnect(to: terminal, keptAs: kept) }
    closedBeforeConnecting = []
    if isRemainingHost { discardInputsForEndedShells() }
    renumberWaitingTabs(avoiding: Set(running.map(\.id.rawValue)))
    startWaitingTabs()
    if current.selectedTab?.id == selectedId {
      refreshChrome()
      scheduleHiddenMounts(for: current)
    } else {
      renderSelection()
    }
    beginAwaitingWork()
  }

  func beginAwaitingWork() {
    model.worktreePaletteProvider?.tabsListed()
    guard let onFirstListed else { return }
    self.onFirstListed = nil
    terminals.whenCaughtUp { [weak self] in
      if self?.isTerminatingHarness == false { onFirstListed() }
    }
  }

  func keep(_ tab: WorkspaceTab) {
    guard tab.activated, let body = tab.terminalBody, let index = store.workspaceIndex(of: tab)
    else { return }
    var kept = KeptTab(
      tabId: tab.id, workspaceId: workspaces[index].id, cwd: tab.cwd,
      openedByJob: tab.isJobTab ? true : nil)
    if case .live(let session, let report) = body.agentSlot {
      (kept.agent, kept.report) = (session, report)
    }
    do { body.terminal.keep(try kept.encoded()) } catch {
      NSLog("%@", "[terminal] failed to encode the state of tab \(tab.id): \(error)")
    }
  }

  func closeTerminals(of tabs: [WorkspaceTab]) {
    for body in tabs.compactMap(\.terminalBody) {
      if body.mayHaveShell, !terminals.canStartTerminals {
        closedBeforeConnecting.insert(body.tabId)
      }
      body.terminal.close()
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
    tab.reconnect(to: running, agent: kept.agentSlot)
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
    let replaced = tab.renumber(id, with: tab.isTerminal ? terminals.makeTerminal(for: id) : nil)
    reconcileTabFaces()
    replaced?.close()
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
    where ref.tab.isTerminal && ref.tab.tabFace != nil && !ref.tab.activated {
      wakeTab(ref.tab, in: workspaces[ref.workspaceIndex])
    }
  }
}
