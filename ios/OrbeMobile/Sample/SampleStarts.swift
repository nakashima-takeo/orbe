import Foundation

extension SampleData {
  static let lostStart = StartRef(mac: macBookPro, id: UUID())
  static let docsStart = StartRef(mac: macBookPro, id: UUID())
  static let wordingStart = StartRef(mac: macBookPro, id: UUID())

  mutating func addStartsInProgress() {
    add(lost(.starting), sending: Self.lostInstruction.id)
    add(wording(.starting), sending: "new")
  }

  mutating func addEndedStarts() {
    add(lost(.failed, message: Self.hookFailure), sending: Self.lostInstruction.id)
    add(docs(.unknown), sending: Self.docsPullRequest.id)
    add(wording(.failed, message: Self.hookFailure), sending: "new")
  }

  mutating func addStartOfClosedWorkspace() {
    add(
      lost(.failed, in: UUID(), message: Self.hookFailure), sending: Self.lostInstruction.id)
  }

  mutating func addStalledStart() {
    add(wording(.notStarted), sending: "new")
    let tab = TabRef(mac: Self.macBookPro, id: 15)
    macs[0].contents?.tabs.append(
      Mac.Tab(
        id: tab.id, workspaceID: Self.core.id, title: "settings-wording",
        startID: Self.wordingStart.id))
    screens[tab] = SampleTexts.trustScreen
  }

  private mutating func add(_ start: Mac.Start, sending source: WorktreeSource.ID) {
    macs[0].contents?.starts.append(start)
    startContents[StartRef(mac: Self.macBookPro, id: start.id)] = Mac.Start.Content(
      prompt: start.excerpt ?? "", source: source)
  }

  private func lost(
    _ state: Mac.Start.State, in workspace: UUID = core.id, message: String? = nil
  ) -> Mac.Start {
    start(Self.lostStart, state, of: Self.lostInstruction, in: workspace, message: message)
  }

  private func docs(_ state: Mac.Start.State) -> Mac.Start {
    start(Self.docsStart, state, of: Self.docsPullRequest, in: Self.core.id, message: nil)
  }

  private func wording(_ state: Mac.Start.State, message: String? = nil) -> Mac.Start {
    Mac.Start(
      id: Self.wordingStart.id, workspaceID: Self.core.id, agent: "claude", state: state,
      excerpt: "設定画面の文言を見直し、表記をそろえてください。", message: message)
  }

  private func start(
    _ ref: StartRef, _ state: Mac.Start.State, of source: WorktreeSource, in workspace: UUID,
    message: String?
  ) -> Mac.Start {
    Mac.Start(
      id: ref.id, workspaceID: workspace, agent: "claude", state: state, number: source.number,
      name: source.title, excerpt: source.prompt, message: message)
  }

  private static let hookFailure = "post-checkout フックが終了コード 1 で失敗しました"
}
