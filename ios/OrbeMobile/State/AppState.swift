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
      if let request = shown?.detail.answerableRequest,
        request != oldValue?.detail.answerableRequest
      {
        openQueue = nil
      }
    }
  }
  var writing: TabRef?
  var openQueue: TabRef?

  var progress: [Operation: Progress] = [:]
  private var questionDrafts: [RequestRef: QuestionDraft] = [:]
  private var revisions: [RequestRef: String] = [:]
  private var instructions: [TabRef: InstructionDraft] = [:]
  var openings: [Opening.Target: Opening] = [:]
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

  func changedAt(_ operation: Operation) -> Date? {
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
    guard let current = macs.all.tab(tab), stall.applies(to: current),
      current.activity != nil || shown?.subject == .tab(tab)
    else {
      progress[.instruct(tab)] = nil
      return
    }
    var changed = false
    if stall.since == nil, let changedAt = current.activity?.changedAt {
      stall.since = changedAt
      changed = true
    }
    if stall.failedAt == nil, case .done = current.activity?.state {
      stall.failedAt = current.activity?.changedAt
      changed = true
    }
    if changed { progress[.instruct(tab)] = .notStarted(stall) }
  }

  func hasEndedOnMac(_ request: RequestRef) -> Bool {
    let operation = Operation.answer(request)
    return macs.all.hasEnded(request) && !isSending(operation) && progress[operation] != .accepted
  }

  func canUnregister(_ mac: Mac.ID) -> Bool {
    !progress.contains { operation, progress in
      switch operation {
      case .start, .cancelQueued: return false
      case .instruct(let tab) where self[instruction: tab].isQueued: return false
      case .answer, .instruct, .cancel, .dismiss, .unregister:
        return progress.isSending && operation.macID == mac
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
    switch route {
    case .worktreeSources: break
    case .detail, .newConversation, .settings, .addMac, .confirmMac: shown = nil
    }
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
    markRead(in: path)
    await macs.suspend()
  }

  private func didMove(from old: [Route]) {
    guard path != old else { return }
    opening?.cancel()
    if case .confirmMac = old.last { macs.cancelRegistration() }
    query = ""
    notice = nil
    (writing, openQueue) = (nil, nil)
    let shared = zip(old, path).prefix { $0 == $1 }.count
    markRead(in: old.dropFirst(shared))
    if path.count > old.count { tidyDrafts() }
  }

  private func markRead(in routes: some Sequence<Route>) {
    for case .detail(let subject) in routes {
      if let failedAt = displayedFailureDate(of: subject) {
        if let tab = unreadFailureTab(for: subject, at: failedAt) {
          macs.markRead(tab, at: failedAt)
        }
      } else if let tab = macs.all.tab(shownBy: subject) {
        macs.markRead(tab)
      }
    }
  }

  private func displayedFailureDate(of subject: Subject) -> Date? {
    guard let shown, shown.subject == subject else { return nil }
    return shown.detail.displayedFailureAt
  }

  private func unreadFailureTab(for subject: Subject, at date: Date) -> TabRef? {
    if let ref = macs.all.tab(shownBy: subject) {
      guard let activity = macs.all.tab(ref)?.activity,
        case .done = activity.state, activity.changedAt == date
      else { return nil }
      return ref
    }
    guard case .start(let start) = subject,
      let tab = macs.all[start.mac]?.contents?.tab(failedAs: start.id, at: date)
    else { return nil }
    return TabRef(mac: start.mac, id: tab.id)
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
    openings = openings.filter { !$0.key.isGone(from: macs) }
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
    let isQueued = queuesInstruction(in: tab)
    await perform(.instruct(tab), named: macs.all.tab(tab)?.title ?? "") { () throws(Failure) in
      writing = tab
      let draft = self[instruction: tab]
      let attempt = self[instruction: tab].attempt(since: since, isQueued: isQueued)
      do throws(Failure) {
        let outcome =
          isQueued
          ? try await queue(draft, in: tab, since: since, attempt: attempt)
          : outcome(
            of: try await macs.instruct(tab, draft.instruction, attempt: attempt), in: tab,
            since: since, text: draft.text)
        if outcome.progress == nil {
          instructions[tab] = nil
          if writing == tab { writing = nil }
        } else {
          self[instruction: tab].endAttempt()
          stopWriting(in: tab)
        }
        return outcome
      } catch {
        if error.hasResult { self[instruction: tab].endAttempt() }
        stopWriting(in: tab)
        throw error
      }
    }
  }

  // 鍵が変わった Mac は別の Mac の恐れがあるので、利用者が警告を読んで選ぶまで進めない。
  func registerAtOnce(_ registration: Registration) async -> Registration.Failure? {
    guard registration.macWithChangedKey == nil, let name = macs.deviceName else { return nil }
    return await register(registration, deviceName: name)
  }

  func register(
    _ registration: Registration, deviceName: String
  ) async -> Registration.Failure? {
    let origin = path.last
    let outcome: Registration.Outcome
    do {
      outcome = try await macs.register(registration, deviceName: deviceName)
    } catch { return error }
    if outcome == .registered { endAttempts(on: registration.macID) }
    select(registration.macID)
    if path.last == origin { path = [] }
    let name = macs.all[registration.macID]?.name ?? registration.macName
    switch outcome {
    case .registered: flash(Notice(text: "\(name) を登録しました"))
    case .endpointChanged: flash(Notice(text: "\(name) の接続先を更新しました"))
    }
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

  // 登録を解除した Mac には、実行した操作の記録が残らない。同じ ID で送り直すと、もう一度実行される。
  private func endAttempts(on mac: Mac.ID) {
    for (tab, draft) in instructions where tab.mac == mac {
      if !(draft.isQueued && isSending(.instruct(tab))) { instructions[tab]?.endAttempt() }
    }
    for target in openings.keys where target.workspace.mac == mac {
      openings[target]?.endAttempt()
    }
    for (operation, state) in progress where operation.macID == mac {
      switch state {
      case .failed(.noResponse, let since), .failed(.unlisted, let since):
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
        progress: .accepted, notice: receipt == .accepted ? "回答を送信しました" : "すでに回答済みです",
        next: tab.map { .detail(.tab($0)) } ?? .list)
    }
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
