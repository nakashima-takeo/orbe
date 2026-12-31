import Foundation
import Observation

enum RootTab: Equatable {
  case agents, workspaces
}

enum Route: Hashable {
  case detail(Subject)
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

  private var drafts: [RequestRef: QuestionDraft] = [:]
  private var selectedMacID: Mac.ID?
  private var noticeTimer: Task<Void, Never>?

  init(macs: SampleMacs) { self.macs = macs }

  subscript(draft request: RequestRef, questions: [Question]) -> QuestionDraft {
    get { drafts[request] ?? QuestionDraft(questions) }
    set { drafts[request] = newValue }
  }

  var selectedMac: Mac? {
    selectedMacID.flatMap { macs.all[$0] } ?? macs.all.first
  }

  var agents: AgentList { AgentList(macs.all) }

  var searchWord: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

  var sections: [WorkspaceSection] {
    WorkspaceSection.sections(of: macs.all, selected: selectedMac?.id, word: searchWord)
  }

  func notice(on route: Route?) -> String? { path.last == route ? notice : nil }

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
    answer(
      request, with: .choice(choice.id, text: text),
      notice: text == nil ? content.notice(for: choice) : "送信しました")
  }

  func submit(_ draft: inout QuestionDraft, to request: RequestRef) {
    guard let answers = draft.answers else { return }
    draft.hasFailed = !answer(request, with: .questions(answers), notice: "回答を送信しました")
  }

  func instruct(_ tab: TabRef, _ text: String) -> Bool {
    finish(notice: "送信しました") {
      try macs.instruct(tab, text)
      return tab
    }
  }

  func start(in workspace: WorkspaceRef, agent: StartOption.ID, prompt: String) -> Bool {
    finish(notice: "送信しました") {
      try macs.start(in: workspace, agent: agent, prompt: prompt)
    }
  }

  func register(_ registration: Registration, deviceName: String) -> Bool {
    finish(notice: "\(registration.macName) を登録しました") {
      try macs.register(registration, deviceName: deviceName)
      select(registration.macID)
      return nil
    }
  }

  func unregister(_ mac: Mac.ID) {
    macs.unregister(mac)
    flash("登録を解除しました")
  }

  private func answer(_ request: RequestRef, with answer: Answer, notice: String) -> Bool {
    let tab = macs.all.tab(waitingOn: request)
    return finish(notice: notice) {
      try macs.answer(request, with: answer)
      return tab
    }
  }

  private func finish(notice: String, _ operation: () throws -> TabRef?) -> Bool {
    do { path = try operation().map { [.detail(.tab($0))] } ?? [] } catch { return false }
    flash(notice)
    return true
  }

  private func didMove(from old: [Route]) {
    guard path != old else { return }
    query = ""
    notice = nil
    for case .detail(.tab(let tab)) in old.dropFirst(path.count) { macs.markRead(tab) }
    if path.count > old.count { tidyDrafts() }
  }

  // 一覧へ戻るアニメーションの間も、閉じる画面が答えを表示しているので、次に画面を開く時に行う。
  private func tidyDrafts() {
    for (request, var draft) in drafts {
      draft.move(to: 0)
      drafts[request] = macs.all.hasEnded(request) ? nil : draft
    }
  }

  private func flash(_ text: String) {
    noticeTimer?.cancel()
    notice = text
    noticeTimer = Task { [weak self] in
      guard (try? await Task.sleep(for: .milliseconds(3200))) != nil else { return }
      self?.notice = nil
    }
  }
}
