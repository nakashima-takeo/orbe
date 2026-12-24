import AppKit
import OrbeSessionLog

/// タブ 1 枚が外部（chrome・Attention・通知・制御 API）へ投影するエージェント状態スナップショット。
struct TabAgentStatus: Equatable {
  enum Message: Equatable {
    case text(String)
    case harness(HarnessProjectedMessage)

    func resolve(with localization: LocalizationStore) -> String {
      switch self {
      case .text(let value): value
      case .harness(let message): message.resolve(with: localization)
      }
    }
  }

  let state: String
  let message: Message?
  let stateChangedAt: Date
  let inquirySessionId: String?
  let inquiryCount: Int

  init(
    state: String,
    message: Message?,
    stateChangedAt: Date,
    inquirySessionId: String? = nil,
    inquiryCount: Int = 0
  ) {
    self.state = state
    self.message = message
    self.stateChangedAt = stateChangedAt
    self.inquirySessionId = inquirySessionId
    self.inquiryCount = inquiryCount
  }
}

/// workspace に属するタブ 1 枚の共通殻（宛先 ID・所属連・明示タイトル・活性化状態）と、
/// 排他直和 `Body`（端末／ハーネス）。エディターは連（`TabGroup`）が持つ。
///
/// 各形態の NSView は作り直さず連の器（`GroupFacesView`）へ差す／隠す／外すだけを行い、
/// 参照同一性と非アクティブ workspace の keep-alive を保つ。
final class WorkspaceTab {
  enum Body {
    case terminal(TerminalTabBody)
    case harness(HarnessTabBody)
  }

  /// 同一性（command + sessionId）の寿命の遷移。上位が所属 workspace を引いてセッションログへ記録する。
  enum IdentityTransition: Equatable {
    case opened(SessionEvent.Agent)
    case closed(SessionEvent.Agent, origin: SessionEvent.CloseOrigin, reason: String?)
  }

  /// 休眠端末タブの agent セッションを resume 起動の `(command, env)` に解決する。
  typealias ResumeSpawn = (AgentSession) -> (command: String, env: [String: String])?

  /// 制御チャネルの宛先 ID（外部からこのタブを一意に指す）。
  let id = IdGen.next()
  let body: Body

  /// 所属の連。付け替えるのは `WindowController` の cd / ハーネス `cwd` 収束のみ。
  var group: TabGroup

  /// materialize 済み側にある現在状態。永続化せず、attach 開始時に true とする。
  private(set) var activated = false

  var onClose: ((TabCloseOrigin) -> Void)?
  var onTitleChange: (() -> Void)?
  var onWindowCommand: ((WindowCommand) -> Void)?

  /// Cmd+R で付けた明示タイトル（sticky・tab 単位）。非 nil・非空なら最優先。空入力で nil へ戻す。
  var explicitTitle: String?

  var kind: TabState.Kind {
    switch body {
    case .terminal: .terminal
    case .harness: .harness
    }
  }

  var isTerminal: Bool { kind == .terminal }

  var terminalBody: TerminalTabBody? {
    if case .terminal(let b) = body { return b }
    return nil
  }

  var harnessBody: HarnessTabBody? {
    if case .harness(let b) = body { return b }
    return nil
  }

  /// 端末・ハーネス両形態のエージェント状態スナップショット。一覧・件数・通知では `attentionStatus` を読む。
  var agentStatus: TabAgentStatus? {
    switch body {
    case .terminal(let b):
      guard let report = b.agentReport else { return nil }
      return TabAgentStatus(
        state: report.state,
        message: report.message.map { .text($0.text) },
        stateChangedAt: report.stateChangedAt)
    case .harness(let b):
      return b.projectedStatus
    }
  }

  /// 一覧・件数・通知に出す状態。ジョブが動かしている会話の状態は、ジョブが知らせる。
  var attentionStatus: TabAgentStatus? {
    harnessBody?.isHeldByJob == true ? nil : agentStatus
  }

  /// 報告中の状態文字列（タブのインジケータ・制御 API が読む共通読み口）。
  var agentState: String? { agentStatus?.state }

  /// 未消費の復元チケット（休眠エージェント）を保持しているか。ジョブの実行が使っている会話は、起きていても数えないので、含まない。
  var isDormantAgent: Bool {
    switch body {
    case .terminal(let b): b.isDormant
    case .harness(let b): !activated && b.isDormant && !b.isUsedByJobRun()
    }
  }

  var tabFace: GroupFacesView.TabFace {
    switch body {
    case .terminal(let b): .terminal(b.terminal)
    case .harness(let b): .harness(b.hostView)
    }
  }

  var cwd: String {
    switch body {
    case .terminal(let b): b.cwd
    case .harness(let b): b.cwd
    }
  }

  /// 報告タイトル（`list_tabs.title` と `ControlEvent.title` の単一ソース）。
  var reportedTitle: String {
    switch body {
    case .terminal(let b): b.surface.title
    case .harness(let b): b.conversationTitle ?? ""
    }
  }

  var groupKey: String { group.key }

  /// 表示タイトル。① `explicitTitle` → ② アプリ／会話タイトル → ③ `TabTitle.derive(pwd:root:)`。
  func displayTitle(workspaceRoot: String?) -> String {
    if let e = explicitTitle, !e.isEmpty { return e }
    return derivedTitle(workspaceRoot: workspaceRoot)
  }

  /// `explicitTitle` を除いた派生タイトル（②③）。インライン改名のプレースホルダにも使う。
  func derivedTitle(workspaceRoot: String?) -> String {
    switch body {
    case .terminal(let b):
      let title = b.surface.title
      if !title.isEmpty, title != b.surface.currentPwd { return title }
      return TabTitle.derive(pwd: b.cwd, root: workspaceRoot)
    case .harness(let b):
      if let title = b.conversationTitle, !title.isEmpty { return title }
      return TabTitle.derive(pwd: b.cwd, root: workspaceRoot)
    }
  }

  /// 端末タブ（通常・エージェント起動）。
  init(cwd: String, group: TabGroup, command: String? = nil, env: [String: String] = [:]) {
    let terminalBody = TerminalTabBody(tabId: id, cwd: cwd, command: command, env: env)
    self.body = .terminal(terminalBody)
    self.group = group
    terminalBody.surface.tab = self
  }

  /// 端末タブの永続復元。`agent` 付きは `.dormant` のまま起こし、materialize 時に resume 解決する。
  init(
    restoringTerminalCwd cwd: String,
    agent: AgentSession?,
    explicitTitle: String?,
    group: TabGroup,
    resumeSpawn: @escaping ResumeSpawn
  ) {
    let terminalBody = TerminalTabBody(
      tabId: id, cwd: cwd, agent: agent, resumeSpawn: resumeSpawn)
    self.body = .terminal(terminalBody)
    self.group = group
    self.explicitTitle = explicitTitle
    terminalBody.surface.tab = self
  }

  /// ハーネスタブ（新規・休眠復元）。
  init(
    harnessConversationId conversationId: UUID,
    cwd: String,
    group: TabGroup,
    translucency: ChromeTranslucency = ChromeTranslucency(),
    binding: HarnessTabBinding,
    explicitTitle: String? = nil,
    conversationTitle: String? = nil,
    rebind: HarnessTabBody.Rebind? = nil
  ) {
    let hostView = HarnessTabHostView(translucency: translucency)
    let harnessBody = HarnessTabBody(
      conversationId: conversationId,
      cwd: cwd,
      hostView: hostView,
      binding: binding,
      conversationTitle: conversationTitle,
      rebind: rebind
    )
    self.body = .harness(harnessBody)
    self.group = group
    self.explicitTitle = explicitTitle
    hostView.onWindowCommand = { [weak self] command in self?.onWindowCommand?(command) }
    harnessBody.onTitleChange = { [weak self] in self?.titleChanged() }
  }

  func focus(in window: NSWindow) {
    switch body {
    case .terminal(let b):
      window.makeFirstResponder(b.surface)
    case .harness(let b):
      b.hostView.focus(in: window)
    }
  }

  /// 前面復帰時に、ハーネスタブの作業場所（フォルダ・ブランチ）を読み直す（端末タブは何もしない）。
  @MainActor
  func refreshHarnessWorkingLocation() {
    harnessBody?.hostView.streamModel?.refreshWorkingLocation()
  }

  func recordMaterializationStarted() {
    guard !activated else { return }
    activated = true
    switch body {
    case .terminal(let b):
      b.materialize()
    case .harness(let b):
      b.materialize()
    }
  }

  /// 端末タブのみ `agent-sessions.jsonl` 向け寿命終了を記録する。ハーネスは `HarnessHubRegistry.beginShutdown` が担う。
  func recordDetached(origin: TabCloseOrigin) {
    switch body {
    case .terminal(let b):
      b.recordDetached(origin: origin)
    case .harness:
      break
    }
  }

  func requestWindowCommand(_ command: WindowCommand) {
    onWindowCommand?(command)
  }

  /// 報告タイトルの実変化時に呼ぶ（両形態共通）。
  func titleChanged() {
    ControlServer.shared.emit(.title(tabId: id, title: reportedTitle))
    onTitleChange?()
  }

  /// コールバック・keyDown 最中の解放を避けるため main-queue 1 tick 後に上位へ渡す。
  func close(origin: TabCloseOrigin) {
    DispatchQueue.main.async { [weak self] in self?.onClose?(origin) }
  }

  func tabState() -> TabState {
    switch body {
    case .terminal(let b):
      b.tabState(explicitTitle: explicitTitle)
    case .harness(let b):
      .harness(cwd: b.cwd, conversationId: b.conversationId, explicitTitle: explicitTitle)
    }
  }

  deinit {
    ControlServer.shared.emit(.tabClosed(tabId: id))
  }

  /// chrome の現在地（事実。表現は chrome が持つ）。
  enum Location: Equatable {
    case cwd(String)
    case root(String)
    case file(root: String, relative: String)
    case absolute(String)
    case pullRequest(number: Int, root: String)
  }
}
