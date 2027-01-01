import Foundation

extension AppState {
  enum Operation: Hashable {
    case answer(RequestRef)
    case instruct(TabRef)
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
    let since: Date?
    let text: String?
    let message: String?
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
    var next: Destination
  }

  func outcome(
    of result: InstructionResult, in tab: TabRef, since: Date?, text: String?
  ) -> Outcome {
    let activity = macs.all.tab(tab)?.activity
    let hasChanged = activity?.changedAt != since
    switch (result, activity?.state) {
    case (.started, _),
      (.notStarted, .working) where hasChanged,
      (.notStarted, .done) where hasChanged:
      return Outcome(notice: "送信しました", next: .detail(.tab(tab)))
    case (.notStarted(let message), _):
      return Outcome(
        progress: .notStarted(Stall(since: activity?.changedAt, text: text, message: message)),
        warning: macs.all[tab.mac]?.notStartedText, next: .detail(.tab(tab)))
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

  private func show(_ next: Destination) {
    switch next {
    case .list: path = []
    case .stay: break
    case .detail(let subject): if !isOpen(subject) { path = [.detail(subject)] }
    }
  }

  private func showsFailure(of operation: Operation) -> Bool {
    guard case .instruct(let tab) = operation else { return true }
    return macs.all.tab(tab)?.acceptsInstruction == true
  }
}

extension AppState.Operation {
  var macID: Mac.ID {
    switch self {
    case .answer(let request): request.mac
    case .instruct(let tab): tab.mac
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
    case .start(let target): target.isGone(from: macs)
    case .cancel(let start), .dismiss(let start): macs.hasEnded(start)
    case .unregister(let mac): macs[mac] == nil
    }
  }
}
