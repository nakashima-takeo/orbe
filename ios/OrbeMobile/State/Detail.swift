import Foundation

struct Detail: Equatable {
  struct Header: Equatable {
    let workspace: String
    let title: String
    let agent: String?
    let mac: String?
    var state: Mac.AgentState?
  }

  enum Body: Equatable {
    case request(RequestRef, RequestContent, ending: String? = nil)
    case content(Content, Footer?)
    case start(Mac.Start)

    fileprivate static func startResult(
      _ reason: String, on mac: Mac, dismissing start: StartRef? = nil
    ) -> Self {
      .content(
        .message(reason, heading: "会話の開始時の結果"),
        .status(mac.checkOnMacText, dismissing: start))
    }
  }

  enum Content: Equatable {
    case loading
    case conversation(Conversation, heading: String? = nil, folder: String? = nil)
    case screen(String)
    case permission(Permission)
    case message(String, heading: String? = nil)
  }

  enum Footer: Equatable {
    case reply(TabRef, note: String? = nil, dismissing: StartRef? = nil)
    case working
    case answerOnMac(String)
    case status(String, dismissing: StartRef? = nil)

    fileprivate var dismissing: StartRef? {
      switch self {
      case .reply(_, _, let start), .status(_, let start): start
      case .working, .answerOnMac: nil
      }
    }
  }

  fileprivate struct StallHold: Equatable {
    var snapshot: UUID?
  }

  var header: Header
  var body: Body
  var sources: Set<Source> = []
  private(set) var completionAt: Date?
  private var stallHold: StallHold?
  fileprivate var leftStart: StartRef?
}

extension Detail {
  @MainActor init?(_ subject: Subject, in state: AppState) {
    self.init(subject, in: state, ignoringStart: nil)
  }

  @MainActor fileprivate init?(_ subject: Subject, in state: AppState, ignoringStart: StartRef?) {
    guard let mac = state.macs.all[subject.mac], let contents = mac.contents else { return nil }
    let label = state.macs.all.label(for: mac)
    var reader = DetailReader(
      state: state, mac: mac, contents: contents, ignoringStart: ignoringStart)
    switch state.macs.all.tab(shownBy: subject).map(Subject.tab) ?? subject {
    case .tab(let ref):
      guard let tab = contents.tab(ref.id) else { return nil }
      let requests = contents.requests.filter { $0.owner == .tab(ref.id) }
        .sorted { $0.raisedAt < $1.raisedAt }
      let heading = contents.heading(of: tab)
      header = Header(
        workspace: contents.workspaceName(tab.workspaceID), title: heading.title,
        agent: heading.agent, mac: label,
        state: requests.isEmpty ? tab.activity?.state : .waiting)
      body =
        if let request = requests.first(where: \.isAnswerable) ?? requests.first {
          reader.body(of: request)
        } else {
          reader.body(of: tab, ref)
        }
      completionAt = reader.completionAt(for: body, headerState: header.state, tab: tab, ref: ref)
    case .request(let ref):
      guard let request = contents.requests.first(where: { $0.id == ref.id }),
        let origin = contents.origin(of: request)
      else { return nil }
      header = Header(
        workspace: origin.workspace, title: origin.title, agent: request.agent, mac: label,
        state: .waiting)
      body = reader.body(of: request)
    case .start(let ref):
      guard case .pending(let start) = contents.conversation(startedAs: ref.id) else { return nil }
      let isStarting = start.state == .starting
      header = Header(
        workspace: contents.workspaceName(start.workspaceID),
        title: isStarting ? start.title : "新しい会話", agent: isStarting ? start.agent : nil,
        mac: label, state: isStarting ? .working : nil)
      body = .start(start)
      completionAt = start.state == .failed ? start.stateChangedAt : nil
      if !isStarting {
        let workspace = WorkspaceRef(mac: mac.id, id: start.workspaceID)
        reader.sources = [.start(ref), .startOptions(workspace), .worktreeSources(workspace)]
      }
    }
    sources = reader.sources
    stallHold = reader.stallHold
    leftStart = reader.leftStart ?? ignoringStart
  }

  @MainActor func followed(by current: Detail?, for subject: Subject, in state: AppState) -> Detail
  {
    var next: Detail
    switch body {
    case .start: next = current ?? self
    case .request(let request, let content, _):
      next = staying(on: request, content, with: current, in: state)
    case .content(let content, let footer):
      if let current {
        next = keepingStall(in: current, content: content, footer: footer, for: subject, in: state)
      } else {
        let text = if case .request = subject { Mac.Request.endedText } else { "このタブは閉じられています" }
        let ended: Body =
          switch content {
          case .loading, .message: .content(.message(text), nil)
          case .conversation, .screen, .permission: .content(content, .status(text))
          }
        next = ending(with: ended, header: nil)
      }
    }
    next.leftStart = next.leftStart ?? leftStart
    return next
  }

  @MainActor private func staying(
    on request: RequestRef, _ content: RequestContent, with current: Detail?, in state: AppState
  ) -> Detail {
    guard !state.isSending(.answer(request)) else { return self }
    let mac = state.macs.all[request.mac]
    if state.hasEndedOnMac(request) {
      let failure = state.failure(of: .answer(request))?.textAfterEnding(on: mac?.name ?? "Mac")
      return ending(
        with: .request(request, content, ending: failure ?? Mac.Request.endedText),
        header: current?.header)
    }
    guard let mac, let pending = mac.contents?.requests.first(where: { $0.id == request.id }) else {
      return current ?? self
    }
    var detail = Detail(.request(request), in: state) ?? self
    detail.header = current?.header ?? header
    if !pending.isAnswerable {
      detail.body = .request(request, content, ending: mac.answerOnMacText)
      detail.sources = []
    } else if case .content = detail.body {
      detail.body = .request(request, content)
    }
    return detail
  }

  @MainActor private func keepingStall(
    in current: Detail, content: Content, footer: Footer?, for subject: Subject, in state: AppState
  ) -> Detail {
    guard let stallHold, let ref = state.macs.all.tab(shownBy: subject),
      let mac = state.macs.all[ref.mac], let tab = mac.contents?.tab(ref.id),
      tab.activity == nil, !tab.isDormant, !tab.acceptsInstruction, !tab.isHeldByJob
    else { return current }
    let dismissed = mac.contents?.stalledStart(of: tab).map { StartRef(mac: mac.id, id: $0.id) }
    guard footer?.dismissing == nil || dismissed == footer?.dismissing else { return current }
    var next = current
    next.stallHold = stallHold
    if mac.link == .connected, mac.snapshotID != stallHold.snapshot,
      case .message(let reason, _) = content
    {
      next.stallHold?.snapshot = mac.snapshotID
      next.body = .startResult(reason, on: mac, dismissing: footer?.dismissing)
    } else {
      next.body = body
    }
    return next
  }

  private func ending(with body: Body, header: Header?) -> Detail {
    var detail = self
    detail.body = body
    if let header { detail.header = header } else { detail.header.state = nil }
    detail.sources = []
    detail.completionAt = nil
    detail.stallHold = nil
    return detail
  }
}

extension AppState {
  func header(of workspace: WorkspaceRef, title: String) -> Detail.Header? {
    guard let mac = macs.all[workspace.mac] else { return nil }
    return Detail.Header(
      workspace: macs.all.workspace(workspace)?.name ?? "", title: title, agent: nil,
      mac: macs.all.label(for: mac), state: nil)
  }

  func shownDetail(of subject: Subject) -> Detail? {
    let ignored = shown?.subject == subject ? shown?.detail.leftStart : nil
    let current = Detail(subject, in: self, ignoringStart: ignored)
    guard let shown, shown.subject == subject else { return current }
    return shown.detail.followed(by: current, for: subject, in: self)
  }

  func hasGone(_ subject: Subject) -> Bool {
    guard case .start(let ref) = subject, macs.all.conversation(startedAs: ref) == nil else {
      return false
    }
    guard let shown, shown.subject == subject else { return true }
    return if case .start = shown.detail.body { true } else { false }
  }
}

@MainActor private struct DetailReader {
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

  func completionAt(
    for body: Detail.Body, headerState: Mac.AgentState?, tab: Mac.Tab, ref: TabRef
  ) -> Date? {
    guard case .done = headerState, case .content(let content, _) = body else { return nil }
    return switch content {
    case .conversation(let conversation, _, _)
    where conversation.response != nil || conversation.message != nil:
      state.macs.completionDate(of: .conversation(ref))
    case .screen: state.macs.completionDate(of: .screen(ref))
    case .message(_, heading: nil) where stallHold != nil: tab.activity?.changedAt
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
      if !tab.hasScreen, start != nil { sources.insert(.conversation(ref)) }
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
