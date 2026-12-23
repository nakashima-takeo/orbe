import AppKit
import XCTest

@testable import Orbe

/// 休眠チケットを 1 枚だけ持つ背景 workspace 付きの駆動台。
private struct DormantTicketFixture {
  let wc: WindowController
  let tab: WorkspaceTab
  let ticket: AgentSession
  /// 起床で再開する CLI として PATH に置いた偽の実行体。
  let cli: FakeAgent
}

/// `report_agent` が `AgentSlot`（none / dormant / live）へ与える**遷移そのもの**を固定する。
/// 隣の +StateEmit が wire（`agent_state`）を、既存の本体ファイル群が Attention 投影を測るのに対し、
/// ここが測るのは状態機械の帰結——slot・`list_tabs`・`tabState()`・チケット消費の 4 面。
///
/// 壊れると、①偽の報告が未消費の復元チケットを書き換えて resume の鍵（sessionId）が失われる
/// （再起動後に二度と resume できず、しかも `list_tabs` は偽の値を返すので呼び手は気づけない）、
/// ②sessionId の無い resume 不能な同一性が永続記録に載る、③チケットを消費したタブの初回報告で鍵が落ち、
/// 次の再起動から resume できない、のいずれかに陥る。
///
/// 重要: 本体ファイルと同じく実 NSWindow ＋ 実 libghostty を起動する（ヘッドレスではない）。
extension WindowControllerReportAgentTests {

  // MARK: - fixtures / helpers

  /// アクティブ workspace（素のシェル）＋ **一度も activate していない**背景 workspace（agent タブ 1 枚）で
  /// 起動する。背景側は mount されないのでタブは `.dormant`（未消費チケット）のまま留まる。
  private func makeControllerAndDormantTicket(command: String, sessionId: String) throws
    -> DormantTicketFixture
  {
    let ticket = AgentSession(command: command, sessionId: sessionId)
    let file = WorkspacesFile(
      version: WorkspacePersistence.version, activeWorkspace: 0,
      workspaces: [
        WorkspaceState(
          name: "main", rootPath: "/tmp", activeTab: 0,
          tabs: [TabState(cwd: "/tmp", agent: nil, explicitTitle: nil)]),
        WorkspaceState(
          name: "sleeping", rootPath: "/tmp", activeTab: 0,
          tabs: [TabState(cwd: "/w", agent: ticket, explicitTitle: nil)]),
      ])
    try JSONEncoder().encode(file).write(to: workspacesFile())
    let cli = try stageFakeAgent(command)
    let wc = WindowController()
    let workspace = try XCTUnwrap(wc.workspaces.first { $0.name == "sleeping" })
    XCTAssertFalse(workspace.activated, "前提: 未 activate の workspace はタブを mount しない")
    let tab = try XCTUnwrap(workspace.tabs.first)
    XCTAssertEqual(tab.terminalBody!.agentSlot, .dormant(ticket), "前提: 復元直後は未消費のチケット")
    return DormantTicketFixture(wc: wc, tab: tab, ticket: ticket, cli: cli)
  }

  /// `list_tabs` から当該タブの行を引く。
  private func listTabRow(_ wc: WindowController, tabId: Int) -> [String: Any]? {
    (try? wc.controlListTabs(workspaceId: nil).get())?.first { $0["tabId"] as? Int == tabId }
  }

  /// 復元単位が持つ agent セッション。cwd は実 surface だと `currentPwd` が入って
  /// 実行環境に依存するため、比べるのは agent だけにする。
  private func snapshotAgent(_ tab: WorkspaceTab) -> AgentSession? { tab.tabState().agent }

  // MARK: - .dormant × report（破棄）

  /// 休眠チケット宛の報告は完全に破棄される——slot は Equatable で不変のまま、`list_tabs` にも
  /// 偽の CLI 名・sessionId・状態が一切漏れない。dormant タブは surface 未生成で報告主の
  /// プロセスが存在しえないため、届く報告は必ず偽物。
  func testDormantTicketDiscardsForgedReportOnSlotAndListTabs() throws {
    let f = try makeControllerAndDormantTicket(command: "claude", sessionId: "resume-1")

    f.wc.controlReportAgent(
      tab: f.tab,
      report: AgentHookReport(
        agent: "codex", state: "waiting", sessionId: "forged",
        message: AgentMessage(text: "synthetic")))

    XCTAssertEqual(f.tab.terminalBody!.agentSlot, .dormant(f.ticket), "報告は破棄され slot は完全に不変")
    let row = try XCTUnwrap(listTabRow(f.wc, tabId: f.tab.id))
    XCTAssertTrue(row["agentState"] is NSNull, "休眠タブに報告状態は載らない")
    XCTAssertEqual(row["agentSessionId"] as? String, "resume-1", "偽の sessionId が resume の鍵を潰さない")
  }

  // MARK: - .dormant × clear（破棄）

  /// 休眠チケット宛の clear も破棄される。clear が届いても永続記録（tabState の agent）は
  /// チケットのまま残る——ここが壊れると、休眠中の保存でチケットの同一性が消え、休眠数だけが
  /// 残る半壊状態のまま再起動して resume できなくなる。
  func testDormantTicketDiscardsClearAndKeepsTicketOnEveryObservedFace() throws {
    let f = try makeControllerAndDormantTicket(command: "claude", sessionId: "resume-1")

    f.wc.controlReportAgent(tab: f.tab, report: AgentHookReport(agent: "claude", state: "clear"))

    XCTAssertEqual(f.tab.terminalBody!.agentSlot, .dormant(f.ticket), "clear も破棄され slot は完全に不変")
    let row = try XCTUnwrap(listTabRow(f.wc, tabId: f.tab.id))
    XCTAssertTrue(row["agentState"] is NSNull)
    XCTAssertEqual(row["agentSessionId"] as? String, "resume-1")
    XCTAssertEqual(snapshotAgent(f.tab), f.ticket, "休眠のままの保存でチケットの同一性が消えない")
  }

  // MARK: - .none × report（live 化と同一性の確立）

  /// sessionId を運ばない報告でも live 化するが、同一性が未確定なので永続記録には書かない
  /// （resume 不能な死にチケットをディスクへ増やさない）。
  func testFirstReportWithoutSessionIdGoesLiveButPersistsNothing() throws {
    let (wc, tab) = try makeControllerAndTab()

    wc.controlReportAgent(tab: tab, report: AgentHookReport(agent: "claude", state: "working"))

    XCTAssertEqual(
      tab.terminalBody!.agentSlot.session, AgentSession(command: "claude", sessionId: nil),
      "CLI 名だけが立つ")
    XCTAssertEqual(tab.agentState, "working")
    XCTAssertTrue(listTabRow(wc, tabId: tab.id)?["agentSessionId"] is NSNull)
    XCTAssertNil(snapshotAgent(wc.current.tabs[0]), "sessionId 未確定の同一性は永続化しない")
  }

  // MARK: - チケット消費 × 初回報告（鍵の引き継ぎ）

  /// 復元 → 消費 → 初回 hook という resume の本線で、チケットの鍵が生き残る。hook は stdin に
  /// session_id が無ければ params ごと省くため、ここで鍵が落ちると次の保存で永続記録が消え、
  /// 再起動後に二度と resume できない。
  func testFirstHookAfterTicketConsumptionKeepsTheResumeKey() throws {
    let f = try makeControllerAndDormantTicket(command: "claude", sessionId: "resume-1")
    f.tab.recordMaterializationStarted()
    XCTAssertEqual(
      f.tab.terminalBody!.agentSlot, .live(session: f.ticket, report: nil), "前提: 消費済み・初回報告前")
    XCTAssertEqual(
      f.tab.surface!.initialCommand, "\(ShellWord.quoted(f.cli.path)) --resume resume-1",
      "CLI をタブの PATH で絶対パスへ解決して再開する")
    XCTAssertNotNil(f.tab.surface!.initialEnv["PATH"], "起動環境には PATH が入る")

    f.wc.controlReportAgent(tab: f.tab, report: AgentHookReport(agent: "claude", state: "working"))

    XCTAssertEqual(f.tab.terminalBody!.agentSlot.session, f.ticket, "同一 CLI の初回報告はチケットの鍵を残す")
    XCTAssertEqual(
      listTabRow(f.wc, tabId: f.tab.id)?["agentSessionId"] as? String, "resume-1")
    XCTAssertEqual(snapshotAgent(f.tab), f.ticket, "永続記録も鍵を保つ")
  }
}
