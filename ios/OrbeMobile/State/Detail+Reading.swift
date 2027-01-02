import Foundation

@MainActor struct DetailReader {
  let state: AppState
  let mac: Mac
  let contents: Mac.Contents
  let ignoringStart: StartRef?
  var sources: Set<Source> = []
  var stallHold: Detail.StallHold?
  var leftStart: StartRef?

  mutating func body(of request: Mac.Request) -> Detail.Body {
    let ref = RequestRef(mac: mac.id, id: request.id)
    guard request.isAnswerable else {
      return .content(content(of: request, ref), .answerOnMac(mac.answerOnMacText))
    }
    switch self.request(ref) {
    case .loaded(let content): return .request(ref, content)
    case .loading: return .content(waiting, nil)
    case .failed: return .content(Self.unreadable, nil)
    }
  }

  mutating func body(of tab: Mac.Tab, _ ref: TabRef) -> Detail.Body {
    let isSending = state.isSending(.instruct(ref))
    let stall = state.stall(of: ref)
    let listedStart = contents.stalledStart(of: tab)
    let start = listedStart.flatMap { StartRef(mac: mac.id, id: $0.id) == ignoringStart ? nil : $0 }
    if tab.kind == .harness, listedStart == nil,
      let origin = contents.start(of: tab), [.notStarted, .unknown].contains(origin.state)
    {
      leftStart = StartRef(mac: mac.id, id: origin.id)
    }
    if !isSending, stall != nil || start != nil {
      return stalledBody(of: tab, ref, stall: stall, start: start)
    }
    if tab.activity == nil, contents.start(of: tab)?.state == .starting {
      return .content(openingContent(of: tab, ref), nil)
    }
    // エージェントのタブも、最初の報告が届くまでは、シェルと同じ形で届く。
    if tab.isShell, !isSending {
      return .content(tab.isDormant ? dormantGuide : screen(of: ref), nil)
    }
    switch tab.activity?.state {
    case .working: return .content(conversation(of: tab, ref), .working)
    case .waiting where !tab.isHeldByJob: return .content(conversation(of: tab, ref), nil)
    case .waiting, .done, .idle, nil: break
    }
    // Mac が指示を受け取ると、実行中に変わるより先に、受け付けない状態になることがある。
    if tab.acceptsInstruction || isSending {
      let note = tab.isDormant ? "休眠中です。指示を送信すると、会話を再開します。" : nil
      return .content(conversation(of: tab, ref), .reply(ref, note: note))
    }
    return .content(
      tab.hasScreen ? screen(of: ref) : conversation(of: tab, ref),
      .status(tab.isHeldByJob ? "ジョブが使用中です" : "現在、指示を受け付けていません"))
  }

  func completion(
    for body: Detail.Body, headerState: Mac.AgentState?, tab: Mac.Tab, ref: TabRef
  ) -> Detail.Completion? {
    guard case .done = headerState, case .content(let content, _) = body else { return nil }
    if stallHold != nil {
      guard let activity = tab.activity, case .done = activity.state else { return nil }
      return .failure(activity.changedAt)
    }
    return switch content {
    case .conversation(let conversation, _, _)
    where conversation.response != nil || conversation.message != nil:
      state.macs.completionDate(of: .conversation(ref)).map(Detail.Completion.content)
    case .screen: state.macs.completionDate(of: .screen(ref)).map(Detail.Completion.content)
    case .loading, .conversation, .permission, .message: nil
    }
  }

  private mutating func stalledBody(
    of tab: Mac.Tab, _ ref: TabRef, stall: AppState.Stall?, start: Mac.Start?
  ) -> Detail.Body {
    let dismissed = start.map { StartRef(mac: mac.id, id: $0.id) }
    let message = stall?.message ?? start?.message
    let failedAt = stall?.failedAt ?? start?.stateChangedAt
    let isNewHarness = stall?.isNewHarness ?? (tab.kind == .harness && start?.stateChangedAt != nil)
    let isUnverified = isNewHarness && tab.activity == nil
    if isNewHarness, !isUnverified, message != nil {
      stallHold = Detail.StallHold(snapshot: mac.snapshotID)
    }
    if message != nil, !tab.hasScreen, !tab.acceptsInstruction, !tab.isHeldByJob,
      case .done = tab.activity?.state, failedAt == nil || tab.activity?.changedAt == failedAt
    {
      sources.insert(.conversation(ref))
    }
    if isUnverified, let reason = message {
      if start != nil { sources.insert(.conversation(ref)) }
      return .startResult(reason, on: mac, dismissing: dismissed)
    }
    return .content(
      stalledContent(of: tab, ref, message: message),
      tab.acceptsInstruction
        ? .reply(ref, note: mac.notStartedNote, dismissing: dismissed)
        : .status(isUnverified ? mac.checkOnMacText : mac.notStartedText, dismissing: dismissed))
  }

  private mutating func stalledContent(
    of tab: Mac.Tab, _ ref: TabRef, message: String?
  ) -> Detail.Content {
    if tab.hasScreen { return screen(of: ref) }
    if tab.isDormant { return tab.isShell ? dormantGuide : conversation(of: tab, ref) }
    return message.map { .message($0) } ?? conversation(of: tab, ref)
  }

  private mutating func openingContent(of tab: Mac.Tab, _ ref: TabRef) -> Detail.Content {
    guard tab.hasScreen else { return waiting }
    let screen = screen(of: ref)
    guard case .screen(let text) = screen, text.allSatisfy(\.isWhitespace) else { return screen }
    return waiting
  }

  private mutating func content(of request: Mac.Request, _ ref: RequestRef) -> Detail.Content {
    let folder: String? =
      if case .background(_, let folder) = request.owner, !folder.isEmpty { folder } else { nil }
    let headingOnly = Detail.Content.conversation(
      Conversation(), heading: request.heading, folder: folder)
    if case .tab(let id) = request.owner {
      let tab = TabRef(mac: mac.id, id: id)
      guard contents.tab(id)?.hasScreen != true else { return screen(of: tab) }
      return switch conversation(tab) {
      case .loaded(let conversation): .conversation(conversation, heading: request.heading)
      case .loading: waiting
      case .failed: headingOnly
      }
    }
    return switch self.request(ref) {
    case .loaded(.permission(let permission)): .permission(permission)
    case .loading: waiting
    case .loaded, .failed: headingOnly
    }
  }

  private mutating func conversation(of tab: Mac.Tab, _ ref: TabRef) -> Detail.Content {
    switch conversation(ref) {
    case .loaded(let conversation) where tab.showsScreen(insteadOf: conversation):
      return screen(of: ref)
    case .loaded(let conversation) where conversation.isEmpty:
      return .message("会話の記録がありません。")
    case .loaded(let conversation) where tab.activity?.state == .working:
      return .conversation(Conversation(prompt: conversation.prompt))
    case .loaded(var conversation):
      if state.isSending(.instruct(ref)) { conversation.message = nil }
      return .conversation(conversation)
    case .loading: return waiting
    case .failed: return Self.unreadable
    }
  }

  private mutating func screen(of tab: TabRef) -> Detail.Content {
    sources.insert(.screen(tab))
    return switch state.macs.screen(of: tab) {
    case .loaded(let text): .screen(text)
    case .loading: waiting
    case .failed: Self.unreadable
    }
  }

  private mutating func conversation(_ tab: TabRef) -> Loading<Conversation> {
    sources.insert(.conversation(tab))
    return state.macs.conversation(of: tab)
  }

  private mutating func request(_ ref: RequestRef) -> Loading<RequestContent> {
    sources.insert(.request(ref))
    return state.macs.content(of: ref)
  }

  private var waiting: Detail.Content {
    mac.outage == nil ? .loading : .message("\(mac.name) に接続できないため、表示できません。")
  }

  private var dormantGuide: Detail.Content {
    .message("休眠中です。\(mac.name) で開くと、画面の文字が表示されます。")
  }

  private static let unreadable = Detail.Content.message("内容を読み取れませんでした。")
}
