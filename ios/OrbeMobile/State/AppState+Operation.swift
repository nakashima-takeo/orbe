import Foundation

extension AppState {
  enum Operation: Hashable {
    case answer(RequestRef)
    case instruct(TabRef)
    case cancelQueued(QueuedRef)
    case start(Opening.Target)
    case cancel(StartRef)
    case dismiss(StartRef)
    case unregister(Mac.ID)
  }

  enum Progress: Equatable {
    case sending(Choice.ID? = nil)
    case failed(Failure, since: Date? = nil)
    case accepted
    case notStarted(Stall)

    var isSending: Bool { if case .sending = self { true } else { false } }
  }

  struct Stall: Equatable {
    var since: Date?
    let text: String?
    let message: String?
    let isNewHarness: Bool
    var failedAt: Date?

    func status(on mac: Mac) -> String {
      isNewHarness && since == nil ? mac.checkOnMacText : mac.notStartedText
    }

    func applies(to tab: Mac.Tab) -> Bool {
      guard isNewHarness else { return !tab.isDormant && since == tab.activity?.changedAt }
      guard tab.isUnconnectedHarness else { return false }
      guard let activity = tab.activity else { return since == nil }
      switch activity.state {
      case .working:
        return failedAt.map { activity.changedAt <= $0 } ?? (activity.changedAt == since)
      case .done: return failedAt.map { activity.changedAt == $0 } ?? (since != nil)
      case .waiting, .idle: return false
      }
    }
  }
}

extension AppState {
  enum Destination {
    case list, stay, detail(Subject)
  }

  struct Outcome {
    var progress: Progress?
    var notice: String?
    var warning: String?
    var alert: String?
    var next: Destination
  }

  func outcome(
    of result: InstructionResult, in tab: TabRef, since: Date? = nil, text: String? = nil,
    isNewHarness: Bool = false
  ) -> Outcome {
    let current = macs.all.tab(tab)
    let changedAt = current?.activity?.changedAt
    let canPromote = !isNewHarness && changedAt != since
    switch (result, current?.activity?.state) {
    case (.started, _),
      (.notStarted, .working) where canPromote, (.notStarted, .done) where canPromote:
      return Outcome(notice: "送信しました", next: .detail(.tab(tab)))
    case (.notStarted(let message, let at), _):
      let stall = Stall(
        since: changedAt, text: text, message: message, isNewHarness: isNewHarness, failedAt: at)
      if isNewHarness, let current, !stall.applies(to: current) {
        return Outcome(warning: macs.all[tab.mac]?.checkOnMacText, next: .detail(.tab(tab)))
      }
      return Outcome(
        progress: .notStarted(stall), warning: macs.all[tab.mac].map(stall.status),
        next: .detail(.tab(tab)))
    }
  }

  func perform(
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
        show(outcome.next)
        if let alert = outcome.alert { warn(alert, about: nil) }
      } else if let warning = outcome.alert ?? outcome.warning {
        warn(warning, about: name)
      }
      if let notice = outcome.notice { flash(Notice(text: notice)) }
    } catch {
      progress[operation] = .failed(error, since: since)
      guard path.last != origin || !showsFailure(of: operation) else { return }
      let failure = failure(of: operation) ?? error
      warn(failure.text(of: operation, on: operation.mac(in: macs.all)), about: name)
    }
  }

  private func show(_ next: Destination) {
    switch next {
    case .list: path = []
    case .stay: break
    case .detail(let subject): if !isOpen(subject) { path = [.detail(subject)] }
    }
  }

  private func showsFailure(of operation: Operation) -> Bool {
    switch operation {
    case .instruct(let tab): instructionInput?.tab == tab
    case .cancelQueued(let ref): openDetail?.tab == ref.tab && macs.all.lists(ref)
    case .answer, .start, .cancel, .dismiss, .unregister: true
    }
  }
}

extension AppState.Operation {
  var macID: Mac.ID {
    switch self {
    case .answer(let request): request.mac
    case .instruct(let tab): tab.mac
    case .cancelQueued(let ref): ref.tab.mac
    case .start(let target): target.workspace.mac
    case .cancel(let start), .dismiss(let start): start.mac
    case .unregister(let mac): mac
    }
  }

  func mac(in macs: [Mac]) -> String { macs[macID]?.name ?? "Mac" }

  func hasLostTarget(in macs: [Mac]) -> Bool {
    switch self {
    case .answer(let request): macs.hasEnded(request)
    case .instruct(let tab): macs.hasClosed(tab)
    case .cancelQueued(let ref): !macs.lists(ref)
    case .start(let target): target.isGone(from: macs)
    case .cancel(let start), .dismiss(let start): macs.hasEnded(start)
    case .unregister(let mac): macs[mac] == nil
    }
  }
}
