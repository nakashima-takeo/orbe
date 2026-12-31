import Foundation
import Observation

enum RootTab: Equatable {
  case agents, workspaces
}

enum Route: Hashable {
  case detail(Subject, draft: QuestionDraft? = nil)
  case newConversation(WorkspaceRef)
  case settings(opening: Mac.ID? = nil)
  case addMac
  case confirmMac(Registration, hasFailed: Bool = false)
}

@MainActor @Observable final class AppState {
  let macs: SampleMacs
  private(set) var root = RootTab.agents
  private(set) var notice: String?
  var query = ""
  var path: [Route] = [] {
    didSet { didMove(from: oldValue) }
  }

  private var selectedMacID: Mac.ID?
  private var noticeTimer: Task<Void, Never>?
  private let sleep: @Sendable (Duration) async throws -> Void

  init(
    macs: SampleMacs,
    sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
  ) {
    self.macs = macs
    self.sleep = sleep
  }

  var selectedMac: Mac? {
    selectedMacID.flatMap { macs.all[$0] } ?? macs.all.first
  }

  var agents: AgentList { AgentList(macs.all) }

  var searchWord: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

  var sections: [WorkspaceSection] {
    WorkspaceSection.sections(of: macs.all, selected: selectedMac?.id, word: searchWord)
  }

  func show(_ root: RootTab) {
    self.root = root
    query = ""
  }

  func select(_ mac: Mac.ID) { selectedMacID = mac }

  func open(_ route: Route) { path.append(route) }

  func openNewConversation(in workspace: WorkspaceRef) {
    select(workspace.mac)
    path.append(.newConversation(workspace))
  }

  func choose(
    _ choice: Choice, for request: RequestRef, _ content: RequestContent, text: String? = nil
  ) -> Bool {
    returningToRoot(notice: text == nil ? content.notice(for: choice) : "送信しました") {
      try macs.answer(request, with: .choice(choice.id, text: text))
    }
  }

  func submit(_ draft: inout QuestionDraft, to request: RequestRef) {
    guard let answers = draft.answers else { return }
    draft.hasFailed = !returningToRoot(notice: "回答を送信しました") {
      try macs.answer(request, with: .questions(answers))
    }
  }

  func instruct(_ tab: TabRef, _ text: String) -> Bool {
    returningToRoot(notice: "送信しました") { try macs.instruct(tab, text) }
  }

  func start(in workspace: WorkspaceRef, agent: StartOption.ID, prompt: String) -> Bool {
    returningToRoot(notice: "送信しました") {
      try macs.start(in: workspace, agent: agent, prompt: prompt)
    }
  }

  func register(_ registration: Registration, deviceName: String) -> Bool {
    returningToRoot(notice: "\(registration.macName) を登録しました") {
      try macs.register(registration, deviceName: deviceName)
      select(registration.macID)
    }
  }

  func unregister(_ mac: Mac.ID) {
    macs.unregister(mac)
    flash("登録を解除しました")
  }

  private func returningToRoot(notice: String, _ operation: () throws -> Void) -> Bool {
    do { try operation() } catch { return false }
    path = []
    flash(notice)
    return true
  }

  private func didMove(from old: [Route]) {
    guard path != old else { return }
    query = ""
    notice = nil
    for case .detail(.tab(let tab), _) in old.dropFirst(path.count) { macs.markRead(tab) }
  }

  private func flash(_ text: String) {
    noticeTimer?.cancel()
    notice = text
    noticeTimer = Task { [weak self, sleep] in
      guard (try? await sleep(.milliseconds(3200))) != nil else { return }
      self?.notice = nil
    }
  }
}
