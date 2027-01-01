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

    fileprivate static func startResult(_ reason: String, on mac: Mac) -> Self {
      .content(.message(reason, heading: "会話の開始時の結果"), .status(mac.checkOnMacText))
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
    case reply(TabRef, note: String? = nil)
    case working
    case answerOnMac(String)
    case status(String)
  }

  var header: Header
  var body: Body
  var sources: Set<Source> = []
  private var stallSnapshot: Int?
}

extension Detail {
  @MainActor init?(_ subject: Subject, in state: AppState) {
    guard let mac = state.macs.all[subject.mac], let contents = mac.contents else { return nil }
    let label = state.macs.all.label(for: mac)
    var reader = DetailReader(state: state, mac: mac, contents: contents)
    switch subject {
    case .tab(let ref):
      guard let tab = contents.tab(ref.id) else { return nil }
      let requests = contents.requests.filter { $0.owner == .tab(ref.id) }
        .sorted { $0.raisedAt < $1.raisedAt }
      header = Header(
        workspace: contents.workspaceName(tab.workspaceID), title: tab.title,
        agent: tab.agent, mac: label,
        state: requests.isEmpty ? tab.activity?.state : .waiting)
      body =
        if let request = requests.first(where: \.isAnswerable) ?? requests.first {
          reader.body(of: request)
        } else {
          reader.body(of: tab, ref)
        }
    case .request(let ref):
      guard let request = contents.requests.first(where: { $0.id == ref.id }),
        let origin = contents.origin(of: request)
      else { return nil }
      header = Header(
        workspace: origin.workspace, title: origin.title, agent: request.agent, mac: label,
        state: .waiting)
      body = reader.body(of: request)
    }
    sources = reader.sources
    stallSnapshot = reader.stallSnapshot
  }

  func showsCompletion(includingRead: Bool) -> Bool {
    switch header.state {
    case .done: break
    case .idle where includingRead: break
    default: return false
    }
    guard case .content(let content, _) = body else { return false }
    return switch content {
    case .conversation(let conversation, _, _):
      conversation.response != nil || conversation.message != nil
    case .screen: true
    case .loading, .permission, .message: false
    }
  }

  @MainActor func followed(by current: Detail?, for subject: Subject, in state: AppState) -> Detail
  {
    switch body {
    case .request(let request, let content, _):
      return staying(on: request, content, with: current, in: state)
    case .content(let content, _):
      if var current {
        if let stallSnapshot, case .tab(let ref) = subject, let mac = state.macs.all[ref.mac],
          let tab = mac.contents?.tab(ref.id), tab.activity == nil,
          !tab.isDormant, !tab.acceptsInstruction, !tab.isHeldByJob
        {
          current.stallSnapshot = mac.snapshotGeneration
          if mac.link == .connected, mac.snapshotGeneration != stallSnapshot,
            case .message(let reason, _) = content
          {
            current.body = .startResult(reason, on: mac)
          } else {
            current.body = body
          }
        }
        return current
      }
      let text =
        switch subject {
        case .tab: "このタブは閉じられています"
        case .request: Mac.Request.endedText
        }
      let ended: Body =
        switch content {
        case .loading, .message: .content(.message(text), nil)
        case .conversation, .screen, .permission: .content(content, .status(text))
        }
      return ending(with: ended, header: nil)
    }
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

  private func ending(with body: Body, header: Header?) -> Detail {
    var detail = self
    detail.body = body
    if let header { detail.header = header } else { detail.header.state = nil }
    detail.sources = []
    detail.stallSnapshot = nil
    return detail
  }
}

extension AppState {
  func shownDetail(of subject: Subject) -> Detail? {
    let current = Detail(subject, in: self)
    guard let shown, shown.subject == subject else { return current }
    return shown.detail.followed(by: current, for: subject, in: self)
  }
}

@MainActor private struct DetailReader {
  let state: AppState
  let mac: Mac
  let contents: Mac.Contents
  var sources: Set<Source> = []
  var stallSnapshot: Int?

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
    if let stall = state.stall(of: ref) {
      if stall.isNewHarness, !stall.isUnverified { stallSnapshot = mac.snapshotGeneration }
      if stall.message != nil, !tab.hasScreen, !tab.acceptsInstruction, !tab.isHeldByJob,
        case .done = tab.activity?.state,
        stall.failedAt == nil || tab.activity?.changedAt == stall.failedAt
      {
        sources.insert(.conversation(ref))
      }
      if stall.isUnverified, let reason = stall.message { return .startResult(reason, on: mac) }
      let message = stall.message.map { Detail.Content.message($0) }
      return .content(
        tab.hasScreen ? screen(of: ref) : message ?? conversation(of: tab, ref),
        tab.acceptsInstruction
          ? .reply(ref, note: mac.notStartedNote) : .status(stall.status(on: mac)))
    }
    // エージェントのタブも、最初の報告が届くまでは、シェルと同じ形で届く。
    if tab.isShell, !isSending {
      let guide = Detail.Content.message("休眠中です。\(mac.name) で開くと、画面の文字が表示されます。")
      return .content(tab.isDormant ? guide : screen(of: ref), nil)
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

  private static let unreadable = Detail.Content.message("内容を読み取れませんでした。")
}
