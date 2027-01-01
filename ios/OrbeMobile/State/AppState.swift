import Foundation
import Observation

struct Notice: Equatable {
  enum Kind {
    case done, warning
  }

  let text: String
  var kind = Kind.done
}

@MainActor @Observable final class AppState {
  let macs: any Macs
  private(set) var root = RootTab.agents
  private(set) var notice: Notice?
  var query = ""
  var path: [Route] = [] {
    didSet { didMove(from: oldValue) }
  }
  var shown: (subject: Subject, detail: Detail)? {
    didSet {
      if case .tab(let tab) = oldValue?.subject, oldValue?.subject != shown?.subject {
        updateHarnessStall(for: tab)
      }
      if case .tab(let tab) = shown?.subject { updateHarnessStall(for: tab) }
    }
  }

  private var progress: [Operation: Progress] = [:]
  private var questionDrafts: [RequestRef: QuestionDraft] = [:]
  private var revisions: [RequestRef: String] = [:]
  private var instructions: [TabRef: InstructionDraft] = [:]
  private var openings: [WorkspaceRef: InstructionDraft] = [:]
  private var selectedMacID: Mac.ID?
  private var noticeTimer: Task<Void, Never>?
  private var isActive = false
  var opening: Task<Void, Never>?

  init(macs: any Macs) { self.macs = macs }

  subscript(draft request: RequestRef, questions: [Question]) -> QuestionDraft {
    get { questionDrafts[request] ?? QuestionDraft(questions) }
    set { questionDrafts[request] = newValue }
  }

  subscript(revision request: RequestRef) -> String {
    get { revisions[request] ?? "" }
    set { revisions[request] = newValue }
  }

  subscript(instruction tab: TabRef) -> InstructionDraft {
    get { instructions[tab] ?? InstructionDraft() }
    set { instructions[tab] = newValue }
  }

  subscript(opening workspace: WorkspaceRef) -> InstructionDraft {
    get { openings[workspace] ?? InstructionDraft() }
    set { openings[workspace] = newValue }
  }

  var selectedMac: Mac? {
    selectedMacID.flatMap { macs.all[$0] } ?? macs.all.first
  }

  var agents: AgentList { AgentList(macs.all) }

  var searchWord: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

  var sections: [WorkspaceSection] {
    WorkspaceSection.sections(of: macs.all, selected: selectedMac?.id, word: searchWord)
  }

  func notice(on route: Route?) -> Notice? { path.last == route ? notice : nil }

  func isSending(_ operation: Operation) -> Bool { progress[operation]?.isSending == true }

  func isSending(_ choice: Choice?, for request: RequestRef) -> Bool {
    progress[.answer(request)] == .sending(choice?.id)
  }

  func failure(of operation: Operation) -> Failure? {
    switch progress[operation] {
    case .failed(.noResponse, let since) where since != changedAt(operation): .unconfirmed
    case .failed(let failure, _): failure
    // 動き出していないと返った指示も、後から動き出すことがある。
    case .notStarted(let stall)
    where stall.since != changedAt(operation) && stall.text == text(of: operation):
      .unconfirmed
    case .sending, .accepted, .notStarted, nil: nil
    }
  }

  private func text(of operation: Operation) -> String? {
    if case .instruct(let tab) = operation { self[instruction: tab].text } else { nil }
  }

  private func changedAt(_ operation: Operation) -> Date? {
    guard case .instruct(let tab) = operation else { return nil }
    return macs.all.tab(tab)?.activity?.changedAt
  }

  func stall(of tab: TabRef) -> Stall? {
    guard case .notStarted(let stall) = progress[.instruct(tab)],
      let current = macs.all.tab(tab), stall.applies(to: current)
    else { return nil }
    return stall
  }

  private func updateHarnessStall(for tab: TabRef) {
    guard case .notStarted(var stall) = progress[.instruct(tab)], stall.isNewHarness else { return }
    guard shown?.subject == .tab(tab), let current = macs.all.tab(tab), stall.applies(to: current)
    else {
      progress[.instruct(tab)] = nil
      return
    }
    if stall.failedAt == nil, case .done = current.activity?.state {
      stall.failedAt = current.activity?.changedAt
      progress[.instruct(tab)] = .notStarted(stall)
    }
  }

  func hasEndedOnMac(_ request: RequestRef) -> Bool {
    let operation = Operation.answer(request)
    return macs.all.hasEnded(request) && !isSending(operation) && progress[operation] != .accepted
  }

  func canUnregister(_ mac: Mac.ID) -> Bool {
    !progress.contains { operation, progress in
      guard progress.isSending else { return false }
      return switch operation {
      case .answer(let request): request.mac == mac
      case .instruct(let tab): tab.mac == mac
      case .unregister(let unregistered): unregistered == mac
      case .start: false
      }
    }
  }

  func show(_ root: RootTab) {
    opening?.cancel()
    self.root = root
    query = ""
  }

  func select(_ mac: Mac.ID) { selectedMacID = mac }

  func open(_ route: Route) {
    shown = nil
    path.append(route)
  }

  func openNewConversation(in workspace: WorkspaceRef) {
    select(workspace.mac)
    path.append(.newConversation(workspace))
  }

  func openRegistration(from code: String) throws(Registration.CodeFailure) {
    path.append(.confirmMac(try macs.registration(from: code)))
  }

  func move(to index: Int, in questions: [Question], for request: RequestRef) {
    self[draft: request, questions].move(to: index)
    if failure(of: .answer(request)) != nil, !hasEndedOnMac(request) {
      progress[.answer(request)] = nil
    }
  }

  func dismissNotice() { notice = nil }

  func resume() {
    isActive = true
    macs.resume()
  }

  func suspend() async {
    guard isActive else { return }
    isActive = false
    opening?.cancel()
    for case .detail(.tab(let tab)) in path { macs.markRead(tab) }
    await macs.suspend()
  }

  private func didMove(from old: [Route]) {
    guard path != old else { return }
    opening?.cancel()
    query = ""
    notice = nil
    for case .detail(.tab(let tab)) in old.dropFirst(path.count) { macs.markRead(tab) }
    if path.count > old.count { tidyDrafts() }
  }

  // 一覧へ戻るアニメーションの間も、閉じる画面が答えを表示しているので、次に画面を開く時に行う。
  private func tidyDrafts() {
    let macs = macs.all
    questionDrafts = questionDrafts.filter { !macs.hasEnded($0.key) }
      .mapValues { draft in
        var draft = draft
        draft.move(to: 0)
        return draft
      }
    revisions = revisions.filter { !macs.hasEnded($0.key) }
    instructions = instructions.filter { !macs.hasClosed($0.key) }
    openings = openings.filter { !macs.hasRemoved($0.key) }
    progress = progress.filter { operation, progress in
      progress.isSending || !operation.hasLostTarget(in: macs)
    }
    for case (.instruct(let tab), .notStarted) in progress
    where stall(of: tab) == nil && failure(of: .instruct(tab)) == nil {
      progress[.instruct(tab)] = nil
    }
  }
}

extension AppState {
  func choose(_ choice: Choice, for request: RequestRef, text: String? = nil) async {
    await answer(request, with: .choice(choice.id, text: text))
  }

  func submit(_ questions: [Question], to request: RequestRef) async {
    guard let answers = self[draft: request, questions].answers else { return }
    await answer(request, with: .questions(answers))
  }

  func instruct(_ tab: TabRef) async {
    let since = changedAt(.instruct(tab))
    await perform(.instruct(tab), named: macs.all.tab(tab)?.title ?? "") { () throws(Failure) in
      let text = self[instruction: tab].text
      let attempt = self[instruction: tab].attempt(since: since)
      do throws(Failure) {
        let start = try await macs.instruct(
          tab, self[instruction: tab].instruction, attempt: attempt)
        let outcome = outcome(of: start, in: tab, since: since, text: text)
        if outcome.progress == nil {
          instructions[tab] = nil
        } else {
          self[instruction: tab].endAttempt()
        }
        return outcome
      } catch {
        if error.hasResult { self[instruction: tab].endAttempt() }
        throw error
      }
    }
  }

  func start(in workspace: WorkspaceRef, agent: StartOption.ID) async {
    let name = macs.all[workspace.mac]?.contents?.workspaceName(workspace.id) ?? ""
    await perform(.start(workspace), named: name) { () throws(Failure) in
      self[opening: workspace].agent = agent
      let attempt = self[opening: workspace].attempt()
      do throws(Failure) {
        let (tab, start) = try await macs.start(
          in: workspace, agent: agent, prompt: self[opening: workspace].instruction,
          attempt: attempt)
        openings[workspace] = nil
        var outcome = outcome(of: start, in: tab, isNewHarness: agent == "harness")
        progress[.instruct(tab)] = outcome.progress
        outcome.progress = nil
        return outcome
      } catch {
        if error.hasResult { self[opening: workspace].endAttempt() }
        throw error
      }
    }
  }

  func register(
    _ registration: Registration, deviceName: String
  ) async -> Registration.Failure? {
    let origin = path.last
    do { try await macs.register(registration, deviceName: deviceName) } catch { return error }
    endAttempts(on: registration.macID)
    select(registration.macID)
    if path.last == origin { path = [] }
    flash(Notice(text: "\(registration.macName) を登録しました"))
    return nil
  }

  func unregister(_ mac: Mac.ID) async {
    guard canUnregister(mac), let name = macs.all[mac]?.name else { return }
    progress[.unregister(mac)] = .sending()
    let removal = await macs.unregister(mac)
    progress[.unregister(mac)] = nil
    switch removal {
    case .confirmed: flash(Notice(text: "登録を解除しました"))
    case .unconfirmed:
      flash(
        Notice(
          text: "登録を解除しました。\(name) の Orbe の「登録済みのデバイス」でも解除してください。", kind: .warning))
    case .notSaved:
      flash(
        Notice(
          text: "この iPhone に変更を保存できず、\(name) の登録を解除できませんでした。空き容量を確認し、もう一度解除してください。",
          kind: .warning))
    }
  }

  private struct Outcome {
    var progress: Progress?
    var notice: String?
    var warning: String?
    var next: TabRef?
  }

  private func outcome(
    of start: Start, in tab: TabRef, since: Date? = nil, text: String? = nil,
    isNewHarness: Bool = false
  ) -> Outcome {
    let current = macs.all.tab(tab)
    let changedAt = current?.activity?.changedAt
    let canPromote = !isNewHarness && changedAt != since
    switch (start, current?.activity?.state) {
    case (.started, _),
      (.notStarted, .working) where canPromote, (.notStarted, .done) where canPromote:
      return Outcome(notice: "送信しました", next: tab)
    case (.notStarted(let message, let at), _):
      let stall = Stall(
        since: changedAt, text: text, message: message, isNewHarness: isNewHarness, failedAt: at)
      if isNewHarness, let current, !stall.applies(to: current) {
        return Outcome(warning: macs.all[tab.mac]?.checkOnMacText, next: tab)
      }
      return Outcome(
        progress: .notStarted(stall), warning: macs.all[tab.mac].map(stall.status), next: tab)
    }
  }

  // 登録を解除した Mac には、実行した操作の記録が残らない。同じ ID で送り直すと、もう一度実行される。
  private func endAttempts(on mac: Mac.ID) {
    for tab in instructions.keys where tab.mac == mac { instructions[tab]?.endAttempt() }
    for workspace in openings.keys where workspace.mac == mac { openings[workspace]?.endAttempt() }
    for (operation, state) in progress where operation.macID == mac {
      switch state {
      case .failed(.noResponse, let since):
        progress[operation] = .failed(.unconfirmed, since: since)
      case .failed(.unreachable, _): progress[operation] = nil
      default: break
      }
    }
  }

  private func answer(_ request: RequestRef, with answer: Answer) async {
    let name =
      macs.all[request.mac]?.contents.flatMap { contents in
        contents.requests.first { $0.id == request.id }.flatMap(contents.origin)?.title
      } ?? ""
    let tab = macs.all.tab(waitingOn: request)
    let choice: Choice.ID? = if case .choice(let id, _) = answer { id } else { nil }
    await perform(.answer(request), choice, named: name) { () throws(Failure) in
      let receipt = try await macs.answer(request, with: answer)
      return Outcome(
        progress: .accepted, notice: receipt == .accepted ? "回答を送信しました" : "すでに回答済みです", next: tab)
    }
  }

  private func perform(
    _ operation: Operation, _ choice: Choice.ID? = nil, named name: String,
    _ work: () async throws(Failure) -> Outcome
  ) async {
    guard !isSending(operation) else { return }
    let since = changedAt(operation)
    progress[operation] = .sending(choice)
    let origin = path.last
    do throws(Failure) {
      let outcome = try await work()
      progress[operation] = outcome.progress
      if path.last == origin {
        path = outcome.next.map { [.detail(.tab($0))] } ?? []
      } else if let warning = outcome.warning {
        warn(warning, about: name)
      }
      if let notice = outcome.notice { flash(Notice(text: notice)) }
    } catch {
      progress[operation] = .failed(error, since: since)
      guard path.last != origin || !showsFailure(of: operation) else { return }
      let failure = failure(of: operation) ?? error
      warn(failure.text(on: operation.mac(in: macs.all)), about: name)
    }
  }

  private func showsFailure(of operation: Operation) -> Bool {
    guard case .instruct(let tab) = operation else { return true }
    return macs.all.tab(tab)?.acceptsInstruction == true
  }

  func warn(_ text: String, about name: String?) {
    let subject = name.map { "「\($0)」: " } ?? ""
    flash(Notice(text: subject + text, kind: .warning))
  }

  func flash(_ notice: Notice) {
    noticeTimer?.cancel()
    self.notice = notice
    guard notice.kind == .done else { return }
    noticeTimer = Task { [weak self] in
      guard (try? await Task.sleep(for: .milliseconds(3200))) != nil else { return }
      self?.notice = nil
    }
  }
}
