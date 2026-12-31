import Foundation

struct Detail: Equatable {
  struct Header: Equatable {
    let workspace: String
    let title: String
    let agent: String?
    let mac: String?
    let state: Mac.AgentState?
  }

  enum Body: Equatable {
    case request(RequestRef, RequestContent)
    case content(Content, Footer?)
  }

  enum Content: Equatable {
    case conversation(Conversation, heading: String? = nil)
    case screen(String)
    case permission(Permission)
  }

  enum Footer: Equatable {
    case reply(TabRef)
    case working
    case answerOnMac(String)
  }

  let header: Header
  let body: Body
}

extension Detail {
  @MainActor init?(_ subject: Subject, in macs: SampleMacs) {
    guard let mac = macs.all[subject.mac], let contents = mac.contents else { return nil }
    let label = macs.all.label(for: mac)
    switch subject {
    case .tab(let ref):
      guard let tab = contents.tab(ref.id) else { return nil }
      let requests = contents.requests.filter { $0.owner == .tab(ref.id) }
        .sorted { $0.raisedAt < $1.raisedAt }
      header = Header(
        workspace: contents.workspaceName(tab.workspaceID), title: tab.title,
        agent: tab.activity?.agent, mac: label,
        state: requests.isEmpty ? tab.activity?.state : .waiting)
      if let request = requests.first(where: \.isAnswerable) ?? requests.first {
        guard let body = Body(request, on: mac, in: macs) else { return nil }
        self.body = body
      } else {
        guard let content = macs.content(of: ref) else { return nil }
        body = .content(Content(content, of: tab), Footer(tab, ref))
      }
    case .request(let ref):
      guard let request = contents.requests.first(where: { $0.id == ref.id }),
        let origin = contents.origin(of: request)
      else { return nil }
      header = Header(
        workspace: origin.workspace, title: origin.title, agent: request.agent, mac: label,
        state: .waiting)
      guard let body = Body(request, on: mac, in: macs) else { return nil }
      self.body = body
    }
  }
}

extension Detail.Body {
  @MainActor fileprivate init?(_ request: Mac.Request, on mac: Mac, in macs: SampleMacs) {
    let ref = RequestRef(mac: mac.id, id: request.id)
    if request.isAnswerable {
      guard let content = macs.content(of: ref) else { return nil }
      self = .request(ref, content)
    } else {
      self = .content(
        Detail.Content(request, ref, in: macs), .answerOnMac(mac.answerOnMacText))
    }
  }
}

extension Detail.Content {
  fileprivate init(_ content: TabContent, of tab: Mac.Tab) {
    switch content {
    case .screen(let text): self = .screen(text)
    case .conversation(let conversation, _):
      let isWorking = tab.activity?.state == .working
      self = .conversation(isWorking ? Conversation(prompt: conversation.prompt) : conversation)
    }
  }

  @MainActor fileprivate init(_ request: Mac.Request, _ ref: RequestRef, in macs: SampleMacs) {
    let tab: TabContent? =
      if case .tab(let id) = request.owner {
        macs.content(of: TabRef(mac: ref.mac, id: id))
      } else { nil }
    switch (tab, macs.content(of: ref)) {
    case (.screen(let text), _), (.conversation(_, screen: let text?), _): self = .screen(text)
    case (.conversation(let conversation, screen: nil), _):
      self = .conversation(conversation, heading: request.heading)
    case (nil, .permission(let permission)): self = .permission(permission)
    case (nil, _): self = .conversation(Conversation(), heading: request.heading)
    }
  }
}

extension Detail.Footer {
  fileprivate init?(_ tab: Mac.Tab, _ ref: TabRef) {
    switch tab.activity?.state {
    case .done, .idle: self = .reply(ref)
    case .working: self = .working
    case .waiting, nil: return nil
    }
  }
}
