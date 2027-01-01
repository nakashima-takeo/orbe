import Foundation

extension AppState {
  subscript(opening target: Opening.Target) -> Opening {
    get {
      if let opening = openings[target] { return opening }
      if case .loaded(let opening) = sent(for: target) { return opening }
      return Opening(agent: target.start.flatMap(macs.all.start)?.agent)
    }
    set { if newValue != self[opening: target] { openings[target] = newValue } }
  }

  func sent(for target: Opening.Target) -> Loading<Opening> {
    guard let ref = target.start, let start = macs.all.start(ref) else { return .loaded(Opening()) }
    let content: Mac.Start.Content
    switch macs.content(of: ref) {
    case .loading: return .loading
    case .failed: return .failed
    case .loaded(let value): content = value
    }
    guard let source = content.source else {
      return .loaded(Opening(text: content.prompt, agent: start.agent, place: .folder))
    }
    let sources = macs.worktreeSources(in: target.workspace)
    if sources == .loading, macs.all.workspace(target.workspace) != nil { return .loading }
    let known: WorktreeSources? = if case .loaded(let value) = sources { value } else { nil }
    return .loaded(
      Opening(
        text: content.prompt, agent: start.agent,
        place: known?.place(for: source)
          ?? .sent(source, number: start.number, name: start.name)))
  }

  func isReading(_ target: Opening.Target) -> Bool {
    openings[target] == nil && sent(for: target) == .loading
  }

  func reason(for target: Opening.Target) -> String? {
    if let start = target.start { return reason(for: start) }
    return macs.all.hasRemoved(target.workspace) ? Self.closedText : nil
  }

  func reason(for ref: StartRef) -> String? {
    guard let mac = macs.all[ref.mac], let start = macs.all.start(ref) else { return nil }
    let content = macs.content(of: ref)
    let isClosed =
      macs.all.workspace(WorkspaceRef(mac: ref.mac, id: start.workspaceID)) == nil
    let uncertainty =
      "会話が始まったかを確認できません。" + (isClosed ? "" : "会話を確認し、始まっていなければ、もう一度送信してください。")
    var lines: [String?] = []
    switch start.state {
    case .starting: return nil
    case .failed: lines = [start.message]
    case .notStarted: lines = [start.message, uncertainty]
    case .unknown:
      let usesWorktree =
        if case .loaded(let content) = content { content.source != nil } else { start.name != nil }
      lines = [
        "\(mac.name) の Orbe が途中で終了しました。" + uncertainty
          + (usesWorktree ? "作成途中の worktree が残っていることがあります。" : "")
      ]
    }
    if content == .failed {
      lines.append("送信した文を読み取れませんでした。" + (isClosed ? "" : "もう一度入力してください。"))
    }
    if isClosed { lines.append(Self.closedText) }
    return lines.compactMap(\.self).joined(separator: "\n")
  }

  private static let closedText = "ワークスペースが閉じられているため、送信できません。"

  func isInProgress(_ operation: Operation) -> Bool {
    isSending(operation) || progress[operation] == .accepted
  }

  func start(_ target: Opening.Target, at place: StartPlace, agent: StartOption.ID) async {
    let workspace = target.workspace
    let name = macs.all[workspace.mac]?.contents?.workspaceName(workspace.id) ?? ""
    var hasStarted = false
    await perform(.start(target), named: name) { () throws(Failure) in
      self[opening: target].place = place
      self[opening: target].agent = agent
      let attempt = self[opening: target].attempt()
      do throws(Failure) {
        let result = try await macs.start(
          in: workspace, from: place.source, agent: agent,
          prompt: self[opening: target].instruction, attempt: attempt)
        openings[target] = nil
        hasStarted = true
        switch result {
        case .received:
          return Outcome(
            notice: "送信しました", next: .detail(.start(StartRef(mac: workspace.mac, id: attempt))))
        case .opened(let tab, let result):
          var outcome = outcome(of: result, in: tab, isNewHarness: agent == "harness")
          progress[.instruct(tab)] = outcome.progress
          outcome.progress = nil
          return outcome
        }
      } catch {
        if error.hasResult { self[opening: target].endAttempt() }
        throw error
      }
    }
    if hasStarted, let replaced = target.start { try? await macs.dismiss(replaced) }
  }

  func cancel(_ start: StartRef) async {
    await perform(.cancel(start), named: macs.all.start(start)?.title ?? "") {
      () throws(Failure) in
      let result = try await macs.cancel(start)
      return Outcome(progress: result == .cancelled ? .accepted : nil, next: .stay)
    }
  }

  func dismiss(_ start: StartRef) async {
    await perform(.dismiss(start), named: macs.all.start(start)?.title ?? "") {
      () throws(Failure) in
      try await macs.dismiss(start)
      return Outcome(progress: .accepted, next: .stay)
    }
  }
}
