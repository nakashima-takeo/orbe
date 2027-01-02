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

    static func startResult(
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

  struct Exchange: Hashable {
    let heading: String?
    let prompt: Excerpt?
    let response: Conversation.Response?
    let showsResponseFirst: Bool

    init(_ conversation: Conversation, heading: String?) {
      self.heading = heading
      prompt = conversation.prompt
      response = conversation.response
      showsResponseFirst = heading == nil && conversation.showsResponseFirst
    }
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

  enum Completion: Equatable {
    case content(Date)
    case failure(Date)
  }

  static let notAcceptingText = "現在、指示を受け付けていません"

  struct StallHold: Equatable {
    var snapshot: UUID?
  }

  var header: Header
  var body: Body
  private(set) var tab: TabRef?
  var sources: Set<Source> = []
  private var completion: Completion?
  private var stallHold: StallHold?
  fileprivate var leftStart: StartRef?

  var completionAt: Date? {
    switch completion {
    case .content(let date), .failure(let date): date
    case nil: nil
    }
  }

  var displayedFailureAt: Date? {
    if case .failure(let date) = completion { date } else { nil }
  }

  var answerableRequest: RequestRef? {
    if case .request(let request, _, nil) = body { request } else { nil }
  }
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
      self.tab = ref
      let requests = contents.requests.filter { $0.owner == .tab(ref.id) }
        .sorted { $0.raisedAt < $1.raisedAt }
      let heading = contents.heading(of: tab)
      header = Header(
        workspace: contents.workspaceName(tab.workspaceID), title: heading.title,
        agent: heading.agent, mac: label,
        state: requests.isEmpty ? tab.activity?.state : .waiting)
      reader.recordLeftStart(of: tab, hasRequests: !requests.isEmpty)
      body =
        if let request = requests.first(where: \.isAnswerable) ?? requests.first {
          reader.body(of: request)
        } else {
          reader.body(of: tab, ref)
        }
      completion = reader.completion(for: body, headerState: header.state, tab: tab, ref: ref)
    case .request(let ref):
      guard let request = contents.requests.first(where: { $0.id == ref.id }),
        let origin = contents.origin(of: request)
      else { return nil }
      header = Header(
        workspace: origin.workspace, title: origin.title, agent: request.agent, mac: label,
        state: .waiting)
      body = reader.body(of: request)
      if case .tab(let id) = request.owner { tab = TabRef(mac: mac.id, id: id) }
    case .start(let ref):
      guard case .pending(let start) = contents.conversation(startedAs: ref.id) else { return nil }
      let isStarting = start.state == .starting
      header = Header(
        workspace: contents.workspaceName(start.workspaceID),
        title: isStarting ? start.title : "新しい会話", agent: isStarting ? start.agent : nil,
        mac: label, state: isStarting ? .working : nil)
      body = .start(start)
      completion = start.state == .failed ? start.stateChangedAt.map(Completion.failure) : nil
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
    next.tab = next.tab ?? tab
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
      let mac = state.macs.all[ref.mac], let contents = mac.contents,
      let tab = contents.tab(ref.id), tab.activity == nil, tab.isUnconnectedHarness,
      !contents.requests.contains(where: { $0.owner == .tab(ref.id) })
    else { return current }
    let dismissed = contents.stalledStart(of: tab).map { StartRef(mac: mac.id, id: $0.id) }
    guard footer?.dismissing == nil || dismissed == footer?.dismissing else { return current }
    var next = current
    next.sources.formUnion(sources)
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
    detail.completion = nil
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
