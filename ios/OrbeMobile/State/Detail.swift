import Foundation

struct Detail: Equatable {
  struct Header: Equatable {
    let workspace: String
    let title: String
    let agent: String?
    let mac: String?
  }

  enum Body: Equatable {
    case request(RequestRef, RequestContent)
    case content(TabContent, Footer?)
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
      header = Header(
        workspace: contents.workspaceName(tab.workspaceID), title: tab.title,
        agent: tab.activity?.agent, mac: label)
      let requests = contents.requests.filter { $0.owner == .tab(ref.id) }
      let answerable = requests.filter(\.isAnswerable).min { $0.raisedAt < $1.raisedAt }
      if let answerable {
        let request = RequestRef(mac: mac.id, id: answerable.id)
        guard let content = macs.content(of: request) else { return nil }
        body = .request(request, content)
      } else {
        guard let content = macs.content(of: ref) else { return nil }
        body = .content(
          content.hidingResponse(tab.activity?.state == .working),
          requests.isEmpty ? Footer(tab, ref) : .answerOnMac(mac.answerOnMacText))
      }
    case .request(let ref):
      guard let request = contents.requests.first(where: { $0.id == ref.id }),
        let origin = contents.origin(of: request)
      else { return nil }
      header = Header(
        workspace: origin.workspace, title: origin.title, agent: request.agent, mac: label)
      if !request.isAnswerable, let tab = origin.tab {
        guard let content = macs.content(of: TabRef(mac: mac.id, id: tab)) else { return nil }
        body = .content(content, .answerOnMac(mac.answerOnMacText))
      } else {
        guard let content = macs.content(of: ref) else { return nil }
        body = .request(ref, content)
      }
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

extension TabContent {
  fileprivate func hidingResponse(_ isHidden: Bool) -> TabContent {
    guard isHidden, case .conversation(let conversation) = self else { return self }
    return .conversation(Conversation(prompt: conversation.prompt, response: nil))
  }
}
