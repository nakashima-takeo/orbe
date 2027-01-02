import Foundation

extension SampleScreen {
  @MainActor func makeState() -> AppState {
    let macs = SampleMacs(
      data, isReadable: self != .unreadable, failingOnce: failures, confirming: confirmation,
      stalling: stalled,
      sources: self == .partial ? SampleData.partialSources : SampleData.worktreeSources)
    let state = AppState(macs: macs)
    state.show(root)
    state.path = path
    switch self {
    case .fail:
      var draft = QuestionDraft(SampleTexts.cleanupQuestions)
      draft.move(to: 1)
      state[draft: SampleData.gatewayRequest, SampleTexts.cleanupQuestions] = draft
      Task { await state.submit(SampleTexts.cleanupQuestions, to: SampleData.gatewayRequest) }
    case .sending:
      let allow = SampleTexts.permissionChoices[0]
      Task { await state.choose(allow, for: SampleData.emitRequest) }
    case .answered:
      Task {
        try? await Task.sleep(for: .seconds(1))
        macs.endOnMac(SampleData.emitRequest)
      }
    case .notice: Task { await state.unregister(SampleData.macMini) }
    case .number, .chosen:
      Task { _ = await state.register(SampleData.registration, deviceName: "iPhone") }
    case .picked: state[opening: .new(in: Self.core)].choose(.source(SampleData.lostInstruction))
    case .folder:
      state[opening: .new(in: Self.core)].choose(.folder)
      state[opening: .new(in: Self.core)].text = "夜間テストが失敗した原因を調べてください。"
    default: operateQueue(in: state, macs)
    }
    return state
  }

  @MainActor private func operateQueue(in state: AppState, _ macs: SampleMacs) {
    let tab = SampleData.rendererTab
    switch self {
    case .queuedOpen, .queuedFull: state.toggleQueue(of: tab)
    case .sentAfter, .queueSending, .queueRefused:
      state[instruction: tab].text = "README の英語版も更新してください。"
      Task { await state.instruct(tab) }
    case .queueTyping:
      state[instruction: SampleData.emitTab].text = "移行が終わったら、docs の表も"
      state.startWriting(in: SampleData.emitTab)
    case .cancelling, .cancelFailed, .cancelGone:
      guard let first = macs.all.tab(tab)?.queued.first else { return }
      if self == .cancelGone { macs.sendQueued(in: tab) }
      Task { await state.cancel(QueuedRef(tab: tab, id: first.id)) }
    default: break
    }
  }

  private var failures: [SampleMacs.Operation: Failure] {
    switch self {
    case .fail: [.answer: .noResponse]
    case .queueRefused:
      [.queue: .refused(reason: "予約した指示が 10 件あります。送られるか取り消されると、追加できます。")]
    case .cancelFailed: [.cancelQueued: .beingSent]
    default: [:]
    }
  }

  private var stalled: SampleMacs.Operation? {
    switch self {
    case .sending: .answer
    case .queueSending: .queue
    case .cancelling: .cancelQueued
    default: nil
    }
  }

  private static let core = WorkspaceRef(mac: SampleData.macBookPro, id: SampleData.core.id)

  private var confirmation: Registration.Confirmation? {
    switch self {
    case .confirm, .number, .rekeyed: Registration.Confirmation(number: "412903")
    case .chosen: Registration.Confirmation(number: "412903", isAccepted: true)
    default: nil
    }
  }

  private var root: RootTab {
    switch self {
    case .spaces, .rate, .server, .new, .add, .confirm, .number, .chosen, .rekeyed, .refused,
      .settings, .dormant, .notice, .sources, .partial, .picked, .folder, .creating, .starts,
      .ended, .failed, .unknown, .closed, .stalled, .failedUnreadable:
      .workspaces
    default: .agents
    }
  }

  private var path: [Route] {
    let registration = SampleData.registration
    var rekeyed = registration
    rekeyed.macWithChangedKey = registration.macName
    return switch self {
    case .list, .offline, .spaces, .connecting, .none, .starts, .ended: []
    case .gw, .fail: [.detail(.tab(SampleData.gatewayTab))]
    case .emit, .sending, .answered, .queuedWait, .queueTyping: [.detail(.tab(SampleData.emitTab))]
    case .plan: [.detail(.tab(SampleData.reconnectTab))]
    case .docs, .cut, .unreadable: [.detail(.tab(SampleData.docsTab))]
    case .job: [.detail(.request(SampleData.jobRequest))]
    case .mac, .tail, .queuedMac: [.detail(.tab(SampleData.cellTab))]
    case .rate: [.detail(.tab(SampleData.rateTab))]
    case .server: [.detail(.tab(SampleData.serverTab))]
    case .new, .notice, .picked, .folder: [.newConversation(Self.core)]
    case .sources, .partial: [.newConversation(Self.core), .worktreeSources(.new(in: Self.core))]
    case .creating, .stalled: [.detail(.start(SampleData.wordingStart))]
    case .failed, .closed, .failedUnreadable: [.detail(.start(SampleData.lostStart))]
    case .unknown: [.detail(.start(SampleData.docsStart))]
    case .add: [.settings(), .addMac]
    case .confirm, .number, .chosen: [.settings(), .addMac, .confirmMac(registration)]
    case .rekeyed: [.settings(), .addMac, .confirmMac(rekeyed)]
    case .refused:
      [.settings(), .addMac, .confirmMac(registration, failure: .unreachable(.noAnswer))]
    case .settings: [.settings(opening: SampleData.macMini)]
    case .diff: [.detail(.request(SampleData.adapterRequest))]
    case .heading: [.detail(.tab(SampleData.buildTab))]
    case .arguments: [.detail(.request(SampleData.issueRequest))]
    case .omitted: [.detail(.request(SampleData.formatRequest))]
    case .multi: [.detail(.request(SampleData.checksRequest))]
    case .scope: [.detail(.request(SampleData.scopedRequest))]
    case .blocked: [.detail(.tab(SampleData.blockedTab))]
    case .dormant: [.detail(.tab(SampleData.dormantTab))]
    case .older: [.detail(.tab(SampleData.olderTab))]
    case .background: [.detail(.request(SampleData.backgroundRequest))]
    case .working, .queued, .queuedMore, .queuedOpen, .queuedFull, .queuedSent, .sentAfter,
      .queuedStop, .queueSending, .queueRefused, .cancelling, .cancelFailed, .cancelGone, .noQueue:
      [.detail(.tab(SampleData.rendererTab))]
    }
  }

  private var data: SampleData {
    let now = Date()
    var data = SampleData(
      now: now, including: extra,
      isMacMiniOffline: [.offline, .settings, .notice].contains(self))
    switch self {
    case .connecting: data.macs[0].link = .connecting
    case .none: data.macs = []
    case .cut:
      data.macs[0].link = .unreachable(
        .tailscaleOff, lastConnected: now.addingTimeInterval(-60 * 60 * 24))
    case .creating, .starts: data.addStartsInProgress()
    case .ended, .failed, .unknown: data.addEndedStarts()
    case .closed: data.addStartOfClosedWorkspace()
    case .stalled: data.addStalledStart()
    case .failedUnreadable:
      data.addEndedStarts()
      data.startContents = [:]
    default: queue(in: &data)
    }
    return data
  }

  private func queue(in data: inout SampleData) {
    switch self {
    case .working: data.continueRenderer(queuing: 0)
    case .queued, .queueSending, .cancelling, .cancelFailed: data.continueRenderer(queuing: 1)
    case .queuedMore, .queuedOpen: data.continueRenderer(queuing: 3)
    case .queuedFull, .queueRefused: data.continueRenderer(queuing: 10)
    case .queuedSent: data.sendQueuedInRenderer(leaving: [SampleData.nextInstructions[1]])
    case .sentAfter: data.finishRenderer(queuing: 0)
    case .queuedStop: data.finishRenderer(queuing: 1)
    case .queuedWait: data.queue([SampleData.docsInstruction], in: SampleData.emitTab)
    case .queuedMac: data.queue([SampleData.docsInstruction], in: SampleData.cellTab)
    case .cancelGone: data.continueRenderer(queuing: 2)
    case .noQueue:
      data.sendQueuedInRenderer(leaving: [])
      for index in data.macs.indices { data.macs[index].offersQueue = false }
    default: break
    }
  }

  private var extra: SampleData.Extra? {
    switch self {
    case .plan: .plan
    case .mac, .queuedMac: .macOnlyRequest(screen: SampleTexts.cellScreen)
    case .tail: .macOnlyRequest(screen: SampleTexts.longCellScreen)
    case .heading: .macOnlyWithoutScreen
    case .diff: .secondRequest
    case .arguments, .omitted: .otherPermissions
    case .multi: .multipleChoice
    case .scope: .scopedPermission
    case .blocked: .blockedTab
    case .dormant: .dormantTab
    case .older: .olderResponse
    case .background: .backgroundOnMac
    default: nil
    }
  }
}
