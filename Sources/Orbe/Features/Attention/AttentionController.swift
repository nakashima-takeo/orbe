import Foundation
import OrbeSound

struct ScreenVisibility {
  var isKey = false
  var isFullScreen = false
  var peekedTab: WorkspaceTab?
}

final class AttentionController {
  struct ChromeNotification {
    let content: AttentionStore.TransientContent
    let settings: EffectiveSettings

    var soundEvent: AgentSoundEvent? {
      switch content {
      case .tab(let row): AgentSoundEvent(rawValue: row.state)
      case .job(let notice, _, _): notice.wait == nil ? .done : .waiting
      }
    }
  }

  let list = AttentionStore()
  let store: SessionStore
  let settings: SettingsStore
  let localization: LocalizationStore
  let soundPlayer: AgentSoundPlaying
  private let presence: UserPresence
  private var presenceObservations: [NSObjectProtocol] = []
  private var cancelAwayCheck: (() -> Void)?
  private weak var lastVisibleTab: WorkspaceTab?
  private(set) var visibility = ScreenVisibility()
  var missedNotices: [JobNotice] = [] {
    didSet { if missedNotices != oldValue { onUpdate?() } }
  }
  var conversationWaits: () -> [ConversationWait] = { [] }
  var conversationStatus: (_ conversation: UUID) -> HarnessStatusProjection? = { _ in nil }
  var triggerProblemNotices: () -> [JobNotice] = { [] }
  var jobSummary: () -> JobSummary? = { nil }
  var listedJobs: () -> [ListedJob] = { [] }
  var onUpdate: (() -> Void)?
  var onJobsChanged: (() -> Void)?
  private var needsRefresh = false
  private var needsJobsRefresh = false

  init(
    store: SessionStore, settings: SettingsStore, localization: LocalizationStore,
    soundPlayer: AgentSoundPlaying, presence: UserPresence
  ) {
    self.store = store
    self.settings = settings
    self.localization = localization
    self.soundPlayer = soundPlayer
    self.presence = presence
    presenceObservations = presence.observe { [weak self] in self?.presenceDidChange() }
  }

  var visibleTab: WorkspaceTab? {
    guard visibility.isKey, !store.workspaces.isEmpty,
      let tab = store.screen.selectedTab(in: store.current),
      !store.screen.showsEditor || visibility.peekedTab === tab
    else { return nil }
    return tab
  }

  var watchedTab: WorkspaceTab? {
    visibleTab.flatMap { presence.read().isPresent ? $0 : nil }
  }

  func screenDidChange(_ visibility: ScreenVisibility) {
    let previous = lastVisibleTab
    self.visibility = visibility
    markSeenTabsRead()
    if visibleTab !== previous { setNeedsRefresh() }
  }

  private func markSeenTabsRead() {
    let (left, shown) = (lastVisibleTab, visibleTab)
    lastVisibleTab = shown
    if let left, left !== shown, store.workspaceIndex(of: left) != nil { markRead(left) }
    shown.map(markRead)
  }

  private func markRead(_ tab: WorkspaceTab) {
    guard let status = tab.agentStatus, status.state == "done" else { return }
    let reading = presence.read()
    guard reading.canSeeScreen, reading.lastOperation >= status.stateChangedAt else { return }
    tab.consumeDoneState()
  }

  private func presenceDidChange() {
    markSeenTabsRead()
    setNeedsRefresh()
  }

  func receive(_ change: SessionChange) {
    switch change {
    case .selectionChanged, .tab(.agentChanged, _): markSeenTabsRead()
    case .tab(.needsAttention, let tab): notification(for: tab).map(deliver)
    default: break
    }
    setNeedsRefresh()
  }

  func setNeedsRefresh() {
    guard !needsRefresh else { return }
    needsRefresh = true
    DispatchQueue.main.async { [weak self] in self?.refresh() }
  }

  func refresh() {
    guard needsRefresh else { return }
    needsRefresh = false
    list.apply(
      rows: AttentionSnapshot.rows(
        of: store.workspaces, adding: jobWaitRows, localization: localization))
    scheduleAwayCheck()
    onUpdate?()
  }

  private func scheduleAwayCheck() {
    guard visibleTabNeedsAttention else {
      cancelAwayCheck?()
      cancelAwayCheck = nil
      return
    }
    guard cancelAwayCheck == nil else { return }
    let remaining = UserPresence.awayDelay - presence.read().secondsSinceInput
    let delay = remaining > 0 ? remaining : UserPresence.awayDelay
    let check = { [weak self] in
      self?.cancelAwayCheck = nil
      self?.presenceDidChange()
    }
    cancelAwayCheck = presence.clock.schedule(presence.clock.now() + delay, .main, check)
  }

  private var visibleTabNeedsAttention: Bool {
    guard let tab = visibleTab else { return false }
    if let state = tab.attentionStatus?.state { return state == "waiting" || state == "done" }
    return conversationWaits().contains { $0.conversation == tab.harnessBody?.conversationId }
  }

  func setNeedsJobsRefresh() {
    guard !needsJobsRefresh else { return }
    needsJobsRefresh = true
    DispatchQueue.main.async { [weak self] in
      self?.needsJobsRefresh = false
      self?.onJobsChanged?()
    }
  }

  func deliver(_ notification: ChromeNotification) {
    playSound(of: notification)
    showTransient(notification)
  }

  func showTransient(_ notification: ChromeNotification) {
    list.noteTransient(
      notification.content,
      dwell: TimeInterval(notification.settings[SettingKeys.menuBarNotificationDuration]))
  }

  private func playSound(of notification: ChromeNotification) {
    guard let event = notification.soundEvent,
      let plan = AgentSoundDecision.plan(event: event, settings: notification.settings)
    else { return }
    soundPlayer.play(plan.source, event: plan.event, volume: plan.volume)
  }

  private func notification(for tab: WorkspaceTab) -> ChromeNotification? {
    guard tab !== watchedTab, tab.activated,
      let workspace = store.workspaces.first(where: { ws in ws.tabs.contains { $0 === tab } }),
      let row = AttentionSnapshot.row(of: tab, in: workspace, localization: localization)
    else { return nil }
    return ChromeNotification(
      content: .tab(row), settings: settings.effective(override: workspace.settingsOverride))
  }
}
