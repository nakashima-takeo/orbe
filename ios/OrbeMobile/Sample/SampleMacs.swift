import Foundation
import Observation

@MainActor @Observable final class SampleMacs {
  enum Operation {
    case answer, instruct, start, register
  }

  struct Unreachable: Error {}

  let scannedRegistration = Registration(macID: SampleData.macStudio, macName: "Mac Studio")

  private(set) var all: [Mac]
  private var tabContents: [TabRef: TabContent]
  private var requestContents: [RequestRef: RequestContent]
  private var failingOnce: Set<Operation>
  private let clock: () -> Date

  init(
    _ data: SampleData, failingOnce: Set<Operation> = [], now: @escaping () -> Date = { Date() }
  ) {
    all = data.macs
    tabContents = data.tabContents
    requestContents = data.requestContents
    self.failingOnce = failingOnce
    clock = now
  }

  var now: Date { clock() }

  func content(of tab: TabRef) -> TabContent? { tabContents[tab] }

  func content(of request: RequestRef) -> RequestContent? { requestContents[request] }

  func startOptions(in workspace: WorkspaceRef) -> [StartOption] {
    [
      StartOption(id: "claude", label: "claude", isDefault: true),
      StartOption(id: "codex", label: "codex", isDefault: false),
      StartOption(id: "agy", label: "agy", isDefault: false),
      StartOption(id: "harness", label: "ハーネス", isDefault: false),
    ]
  }

  func answer(_ request: RequestRef, with answer: Answer) throws {
    try reach(for: .answer)
    let isInterrupt = interrupts(request, answer)
    update(request.mac) { contents in
      guard let owner = contents.requests.first(where: { $0.id == request.id })?.owner
      else { return }
      contents.requests.removeAll { $0.id == request.id || (isInterrupt && $0.owner == owner) }
      guard case .tab(let id) = owner else { return }
      if case .choice(_, let text?) = answer {
        tabContents[TabRef(mac: request.mac, id: id)] = .conversation(Conversation(prompt: text))
      }
      guard !contents.requests.contains(where: { $0.owner == owner }) else { return }
      setState(isInterrupt ? .idle : .working, of: id, in: &contents)
    }
  }

  func instruct(_ tab: TabRef, _ text: String) throws {
    try reach(for: .instruct)
    tabContents[tab] = .conversation(Conversation(prompt: text))
    update(tab.mac) { setState(.working, of: tab.id, in: &$0) }
  }

  func start(in workspace: WorkspaceRef, agent: StartOption.ID, prompt: String) throws -> TabRef {
    try reach(for: .start)
    let last = all[workspace.mac]?.contents?.tabs.map(\.id).max() ?? 0
    let tab = TabRef(mac: workspace.mac, id: last + 1)
    tabContents[tab] = .conversation(Conversation(prompt: prompt))
    update(workspace.mac) { contents in
      contents.tabs.append(
        Mac.Tab(
          id: tab.id, workspaceID: workspace.id, title: prompt,
          activity: Mac.Activity(
            agent: agent == "harness" ? "claude" : agent, state: .working, changedAt: now)))
    }
    return tab
  }

  func markRead(_ tab: TabRef) {
    update(tab.mac) { contents in
      guard let index = contents.tabs.firstIndex(where: { $0.id == tab.id }),
        case .done = contents.tabs[index].activity?.state
      else { return }
      contents.tabs[index].activity?.state = .idle
    }
  }

  func register(_ registration: Registration, deviceName: String) throws {
    try reach(for: .register)
    all.removeAll { $0.id == registration.macID }
    all.append(
      Mac(
        id: registration.macID, name: registration.macName,
        link: .connected(Mac.Contents(workspaces: [SampleData.home]))))
  }

  func unregister(_ mac: Mac.ID) {
    all.removeAll { $0.id == mac }
  }

  private func interrupts(_ request: RequestRef, _ answer: Answer) -> Bool {
    guard case .choice(let id, _) = answer else { return false }
    return content(of: request)?.choices.first { $0.id == id }?.kind == .interrupt
  }

  private func reach(for operation: Operation) throws {
    if failingOnce.remove(operation) != nil { throw Unreachable() }
  }

  private func update(_ mac: Mac.ID, _ change: (inout Mac.Contents) -> Void) {
    guard let index = all.firstIndex(where: { $0.id == mac }), var contents = all[index].contents
    else { return }
    change(&contents)
    all[index].link = .connected(contents)
  }

  private func setState(
    _ state: Mac.AgentState, of tab: Mac.Tab.ID, in contents: inout Mac.Contents
  ) {
    guard let index = contents.tabs.firstIndex(where: { $0.id == tab }) else { return }
    contents.tabs[index].activity?.state = state
    contents.tabs[index].activity?.changedAt = now
  }
}
