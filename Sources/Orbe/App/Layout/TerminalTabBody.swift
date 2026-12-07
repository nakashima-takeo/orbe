import AppKit
import OrbeSessionLog

/// 端末タブ固有の所有物（surface・agent スロット・休眠チケット・hook 報告・寿命遷移）。
final class TerminalTabBody {
  let tabId: Int
  /// materialize 済みの間だけ、所属の連の器の `tabFace` に差さる。
  let terminal: SurfaceScrollView
  var surface: SurfaceView { terminal.surfaceView }

  var onPwdChange: (() -> Void)?
  var onAgentStateChange: (() -> Void)?
  var onIdentityTransition: ((WorkspaceTab.IdentityTransition) -> Void)?

  /// 同一性の遷移を起こすのは `applyReport` / `materialize` / `recordDetached` の 3 メソッドのみ。
  /// 順序は emit → 通知（通知先の done 消費が再入して idle を書くとき履歴が done → idle になる）。
  private(set) var agentSlot: AgentSlot = .none {
    didSet {
      if agentState != oldValue.report?.state {
        ControlServer.shared.emit(
          .agentState(
            tabId: tabId, state: agentState, message: agentReport?.message?.text,
            sessionId: agentSlot.session?.sessionId))
      }
      if agentSlot != oldValue { onAgentStateChange?() }
    }
  }

  var agentReport: AgentReport? { agentSlot.report }
  var agentState: String? { agentReport?.state }
  var isDormant: Bool { agentSlot.isDormant }
  var cwd: String { surface.currentPwd ?? surface.initialCwd }

  private var wakeInput: String?
  private let resumeSpawn: WorkspaceTab.ResumeSpawn?

  init(tabId: Int, cwd: String, command: String? = nil, env: [String: String] = [:]) {
    self.tabId = tabId
    resumeSpawn = nil
    terminal = SurfaceScrollView(surfaceView: SurfaceView(frame: .zero, cwd: cwd))
    surface.initialCommand = command
    surface.initialEnv = env
  }

  init(
    tabId: Int, cwd: String, agent: AgentSession?, resumeSpawn: @escaping WorkspaceTab.ResumeSpawn
  ) {
    self.tabId = tabId
    self.resumeSpawn = resumeSpawn
    terminal = SurfaceScrollView(surfaceView: SurfaceView(frame: .zero, cwd: cwd))
    if let agent { agentSlot = .dormant(agent) }
  }

  func materialize() {
    if case .dormant(let session) = agentSlot {
      let identity = identity(of: agentSlot)
      if let spawn = resumeSpawn?(session, wakeInput.take()) {
        surface.initialCommand = spawn.command
        surface.initialEnv = spawn.env
        agentSlot = .live(session: session, report: nil)
        if let identity { onIdentityTransition?(.opened(identity)) }
      } else {
        agentSlot = .none
        if let identity {
          onIdentityTransition?(.closed(identity, origin: .unresolved, reason: nil))
        }
      }
    }
    OrbeRuntimeEnv.inject(into: &surface.initialEnv, tabId: tabId)
  }

  /// 休眠チケットを起こすとき、再開に会話の最初の入力を 1 度だけ添える（起こす前のみ有効）。
  func addWakeInput(_ input: String) {
    if isDormant { wakeInput = input }
  }

  /// エージェント hook の状態報告を slot へ適用する。戻り値は state の実変化。
  /// `.dormant` 宛は破棄し、同値連続報告ではツール由来文言を弱い報告から守る。
  @discardableResult
  func applyReport(_ report: AgentHookReport, now: Date = Date()) -> Bool {
    let before = identity(of: agentSlot)
    var changed = false
    switch agentSlot {
    case .dormant:
      break
    case .live where report.state == "clear":
      agentSlot = .none
      changed = true
    case .none where report.state == "clear":
      break
    case .none, .live:
      let session =
        agentSlot.session?.updated(command: report.agent, sessionId: report.sessionId)
        ?? AgentSession(command: report.agent, sessionId: report.sessionId)
      if let prior = agentReport, prior.state == report.state {
        let keep = report.message?.source != "tool" && prior.message?.source == "tool"
        agentSlot = .live(
          session: session,
          report: AgentReport(
            state: report.state, message: keep ? prior.message : report.message,
            stateChangedAt: prior.stateChangedAt, foregroundGroup: foreground(reportedBy: report)))
      } else {
        agentSlot = .live(
          session: session,
          report: AgentReport(
            state: report.state, message: report.message, stateChangedAt: now,
            foregroundGroup: foreground(reportedBy: report)))
        changed = true
      }
    }
    let after = identity(of: agentSlot)
    if let before, before != after {
      onIdentityTransition?(.closed(before, origin: .agent, reason: report.reason))
    }
    if let after, before != after { onIdentityTransition?(.opened(after)) }
    return changed
  }

  /// タブが store から外れる前に同一性の終わりを寿命ログへ写す。
  func recordDetached(origin: TabCloseOrigin) {
    guard let identity = identity(of: agentSlot) else { return }
    onIdentityTransition?(.closed(identity, origin: origin.sessionLogOrigin, reason: nil))
  }

  /// 述語を満たす state の live スロットだけ `idle` へ書き戻す（同一性・文言・時刻は維持）。
  func settleReport(toIdleWhere shouldSettle: (String) -> Bool) {
    guard case .live(let session, .some(var report)) = agentSlot, shouldSettle(report.state)
    else { return }
    report.state = "idle"
    agentSlot = .live(session: session, report: report)
  }

  /// OSC 7 で cwd が報告された（`SurfaceView.currentPwd` の didSet が実変化時だけ呼ぶ）。
  func pwdChanged() {
    ControlServer.shared.emit(.pwd(tabId: tabId, path: surface.currentPwd))
    onPwdChange?()
  }

  func tabState(explicitTitle: String?) -> TabState {
    .terminal(
      cwd: cwd,
      agent: agentSlot.session.flatMap { $0.sessionId != nil ? $0 : nil },
      explicitTitle: explicitTitle)
  }

  private func identity(of slot: AgentSlot) -> SessionEvent.Agent? {
    guard let session = slot.session, let sessionId = session.sessionId else { return nil }
    return SessionEvent.Agent(command: session.command, sessionId: sessionId)
  }
}
