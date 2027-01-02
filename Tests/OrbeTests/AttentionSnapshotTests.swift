import XCTest

@testable import Orbe

@MainActor
final class AttentionSnapshotTests: OrbeTestCase {

  private func workspace(name: String, activated: Bool = true) -> Workspace {
    let ws = Workspace(name: name, rootPath: "/tmp/\(name)")
    let tab = WorkspaceTab.alone(cwd: "/tmp/\(name)")
    ws.tabs.append(tab)
    if activated { tab.recordMaterializationStarted() }
    return ws
  }

  private func setState(
    _ ws: Workspace, tab: Int = 0, state: String?, message: String? = nil, at: Date? = nil
  ) {
    let tab = ws.tabs[tab]
    guard let state else {
      clearAgentState(tab)
      return
    }
    setReportedState(tab, state, at: at ?? Date(), message: message.map { AgentMessage(text: $0) })
  }

  func testMixedWorkspaceIncludesOnlyActivatedTab() {
    let ws = workspace(name: "mixed")
    let dormant = WorkspaceTab.alone(cwd: "/tmp/mixed")
    ws.tabs.append(dormant)
    setState(ws, tab: 0, state: "waiting", at: Date())
    setState(ws, tab: 1, state: "done", at: Date().addingTimeInterval(1))

    XCTAssertTrue(ws.activated, "live sibling があれば workspace は activated")
    XCTAssertFalse(dormant.activated)
    XCTAssertEqual(AttentionSnapshot.rows(of: [ws], adding: []).map(\.state), ["waiting"])
    XCTAssertEqual(ws.agentCounts(adding: []), ["waiting": 1])
    XCTAssertEqual(AgentRollup.grandTotal(of: [ws], adding: []), ["waiting": 1])
  }

  func testIdleAndNilExcluded() {
    let idle = workspace(name: "idle")
    setState(idle, state: "idle", at: Date())
    let none = workspace(name: "none")
    setState(none, state: nil)
    let unknown = workspace(name: "unknown")
    setState(unknown, state: "error", at: Date())
    let waiting = workspace(name: "waiting")
    setState(waiting, state: "waiting", at: Date())
    let done = workspace(name: "done")
    setState(done, state: "done", at: Date())
    let working = workspace(name: "working")
    setState(working, state: "working", at: Date())
    let workspaces = [idle, none, unknown, waiting, done, working]
    XCTAssertEqual(
      Set(AttentionSnapshot.rows(of: workspaces, adding: []).map(\.state)),
      ["waiting", "done", "working"])
    XCTAssertEqual(
      AgentRollup.grandTotal(of: workspaces, adding: []),
      ["idle": 1, "waiting": 1, "done": 1, "working": 1], "idle は live 集計だけ、nil/unknown は両面から除外")
  }

  func testSortNewestFirstWithTabIdTieBreak() {
    let base = Date()
    let old = workspace(name: "old")
    setState(old, state: "done", at: base.addingTimeInterval(-100))
    let newer = workspace(name: "newer")
    setState(newer, state: "waiting", at: base)
    let tieA = workspace(name: "tieA")
    setState(tieA, state: "working", at: base.addingTimeInterval(-50))
    let tieB = workspace(name: "tieB")
    setState(tieB, state: "working", at: base.addingTimeInterval(-50))
    let rows = AttentionSnapshot.rows(of: [old, tieA, tieB, newer], adding: [])
    XCTAssertEqual(rows.map(\.workspaceName), ["newer", "tieB", "tieA", "old"])
    XCTAssertGreaterThan(tieB.tabs[0].id, tieA.tabs[0].id, "前提")
  }

  func testWorkingMessageSuppressed() throws {
    let ws = workspace(name: "w")
    setState(ws, state: "working", message: "stale な文言", at: Date())
    let row = try XCTUnwrap(AttentionSnapshot.rows(of: [ws], adding: []).first)
    XCTAssertNil(row.message)
  }

  func testWaitingAndDoneKeepMessage() {
    let w = workspace(name: "w")
    setState(w, state: "waiting", message: "質問文", at: Date())
    let d = workspace(name: "d")
    setState(d, state: "done", message: "最終応答", at: Date().addingTimeInterval(-1))
    let rows = AttentionSnapshot.rows(of: [w, d], adding: [])
    XCTAssertEqual(rows.map(\.message), ["質問文", "最終応答"])
  }

  func testListRowsAndCountExcludeWorking() {
    let base = Date()
    let w = workspace(name: "w")
    setState(w, state: "waiting", at: base)
    let d = workspace(name: "d")
    setState(d, state: "done", at: base.addingTimeInterval(-1))
    let g = workspace(name: "g")
    setState(g, state: "working", at: base.addingTimeInterval(-2))
    let rows = AttentionSnapshot.rows(of: [w, d, g], adding: [])
    XCTAssertEqual(AttentionSnapshot.listRows(rows).map(\.workspaceName), ["w", "d"])
    XCTAssertEqual(AttentionSnapshot.listRows(rows).count, 2)
  }

  func testWorkingSummaryDeduplicatesWorkspacesInAppearanceOrder() {
    let base = Date()
    let a = Workspace(name: "zeta", rootPath: "/tmp/zeta")
    a.tabs.append(WorkspaceTab.alone(cwd: "/tmp/zeta"))
    a.tabs.append(WorkspaceTab.alone(cwd: "/tmp/zeta"))
    a.tabs.forEach { $0.recordMaterializationStarted() }
    setReportedState(a.tabs[0], "working", at: base)
    setReportedState(a.tabs[1], "working", at: base.addingTimeInterval(-1))
    let b = workspace(name: "alpha")
    setState(b, state: "working", at: base.addingTimeInterval(-2))
    let rows = AttentionSnapshot.rows(of: [a, b], adding: [])
    let summary = AttentionSnapshot.workingSummary(rows)
    XCTAssertEqual(summary?.count, 3, "件数は WS 数ではなく working タブ数")
    XCTAssertEqual(summary?.names, ["zeta", "alpha"], "重複排除して出現順（辞書順に直さない）")

    let waitingOnly = workspace(name: "w")
    setState(waitingOnly, state: "waiting", at: base)
    XCTAssertNil(
      AttentionSnapshot.workingSummary(AttentionSnapshot.rows(of: [waitingOnly], adding: [])))
  }

  func testWorkingSummaryTellsSameNamedWorkspacesOnOtherMacsApart() {
    func row(_ tabId: Int, mac: String?) -> AttentionRow {
      AttentionRow(
        source: .tab(tabId), workspaceName: "api", mac: mac, title: "tab", state: "working",
        message: nil, stateChangedAt: Date())
    }
    let rows = [row(1, mac: nil), row(2, mac: "Mac mini"), row(3, mac: "Mac mini")]
    for (language, expected) in [
      (Language.ja, ["api", "api（Mac mini）"]), (.en, ["api", "api (Mac mini)"]),
    ] {
      let summary = AttentionSnapshot.workingSummary(
        rows, localization: LocalizationStore(language: language))
      XCTAssertEqual(summary?.names, expected)
    }
  }

  func testElapsedLabelBoundaries() {
    let now = Date()
    func label(_ seconds: TimeInterval) -> String {
      AttentionSnapshot.elapsedLabel(from: now.addingTimeInterval(-seconds), to: now)
    }
    XCTAssertEqual(label(-10), "0s")
    XCTAssertEqual(label(0), "0s")
    XCTAssertEqual(label(45), "45s")
    XCTAssertEqual(label(59), "59s")
    XCTAssertEqual(label(60), "1m")
    XCTAssertEqual(label(59 * 60), "59m")
    XCTAssertEqual(label(60 * 60), "1h")
    XCTAssertEqual(label(23 * 60 * 60), "23h")
    XCTAssertEqual(label(24 * 60 * 60), "1d")
    XCTAssertEqual(label(3 * 24 * 60 * 60), "3d")
  }
}
