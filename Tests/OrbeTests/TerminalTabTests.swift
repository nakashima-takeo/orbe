import AppKit
import OrbeSessionLog
import XCTest

@testable import Orbe

/// タブ（surface 1 枚と「タブの状態」の所有者）の不変条件を守る。
/// window に未接続なら SurfaceView は libghostty surface を生成しない
/// （生成は viewDidMoveToWindow 依存）ため、libghostty を起動せず検証できる。
final class TerminalTabTests: OrbeTestCase {
  /// 閉鎖要求は onClose を発火し、**発火源を判断せずそのまま素通しする**。
  /// 全ケースを回すのは、素通しがどれか 1 つへの決め打ちに化けるのを止めるため——化けても
  /// コンパイルは通り、「⌘W で閉じたタブが戻らない」か「shell exit まで積む」が静かに起きる。
  ///
  /// 発火は要求の中では起きない——⌘W の keyDown・シェル exit の libghostty コールバックの最中に
  /// 上位が surface を解放すると、戻った先が解放済みの view を触る。
  func testCloseFiresOnCloseCarryingOrigin() {
    for origin in [TabCloseOrigin.gesture, .process, .controlAPI] {
      let tab = TerminalTab.alone(cwd: "/tmp")
      let exp = expectation(description: "onClose fires for \(origin)")
      var received: TabCloseOrigin?
      tab.onClose = {
        received = $0
        exp.fulfill()
      }
      tab.close(origin: origin)
      XCTAssertNil(received, "閉鎖要求の中では発火しない（要求元が戻ってから）")
      wait(for: [exp], timeout: 1.0)
      XCTAssertEqual(received, origin, "close の発火源をそのまま上位へ渡す")
    }
  }

  /// ⌘W（`.closeTab`）は端末面からタブ水準の window コマンドとして上位へ届く。閉じる実体と発火源（`.gesture`）は
  /// `WindowController.handleWindowCommand` が持つ。
  func testCloseTabChromeActionRequestsWindowCommand() {
    let tab = TerminalTab.alone(cwd: "/tmp")
    var received: [WindowCommand] = []
    tab.onWindowCommand = { received.append($0) }
    tab.surface.perform(.closeTab)  // ⌘W の届き先（Keybindings → SurfaceView.perform）
    XCTAssertEqual(received, [.closeTab], "⌘W は window コマンドとして上位へ渡す")
  }

  /// 変化判定は値を持つ surface 側にある——同値の再代入は通知しない。
  func testPwdChangeForwardsOnlyOnRealChange() {
    let tab = TerminalTab.alone(cwd: "/tmp")
    var fired = 0
    tab.onPwdChange = { fired += 1 }
    tab.surface.currentPwd = "/work"
    tab.surface.currentPwd = "/work"
    XCTAssertEqual(fired, 1)
    XCTAssertEqual(tab.cwd, "/work", "実効 cwd は報告値が勝つ")
  }

  func testTitleChangeForwardsOnlyOnRealChange() {
    let tab = TerminalTab.alone(cwd: "/tmp")
    var fired = 0
    tab.onTitleChange = { fired += 1 }
    tab.surface.title = "vim"
    tab.surface.title = "vim"
    XCTAssertEqual(fired, 1)
  }

  /// chrome の再投影はスロットの実変化で鳴る（状態語が同じでも文言・sessionId の更新は変化）。
  func testAgentSlotChangeFiresOnAgentStateChange() {
    let tab = TerminalTab.alone(cwd: "/tmp")
    var fired = 0
    tab.onAgentStateChange = { fired += 1 }
    let at = Date(timeIntervalSince1970: 1000)
    setReportedState(tab, "working", at: at)
    setReportedState(tab, "working", at: at)  // 同値の再代入
    XCTAssertEqual(fired, 1)
    setReportedState(tab, "working", at: at, message: AgentMessage(text: "x", source: "tool"))
    XCTAssertEqual(fired, 2, "文言の更新はスロットの変化")
  }

  // MARK: - displayTitle の precedence（① explicitTitle ?? ② sessionTitle ?? ③ title ?? ④ derived）

  func testDisplayTitleExplicitWins() {
    let tab = TerminalTab.alone(cwd: "/Users/me/proj/src")
    tab.surface.title = "vim"
    tab.explicitTitle = "build"
    XCTAssertEqual(
      tab.displayTitle(workspaceRoot: "/Users/me/proj"), "build", "① explicitTitle が最優先")
  }

  func testDisplayTitleEmptyExplicitFallsThrough() {
    let tab = TerminalTab.alone(cwd: "/tmp")
    tab.surface.title = "vim"
    tab.explicitTitle = ""  // 空は採用しない（②③④へ戻る）
    XCTAssertEqual(tab.displayTitle(workspaceRoot: nil), "vim", "空の explicitTitle は無視し ③ へ")
  }

  func testDisplayTitleIgnoresPwdFallbackTitle() {
    // libghostty は明示タイトル未受信の間、生 pwd を title に入れる（OSC 7 フォールバック）。
    // title == currentPwd ならそれは pwd フォールバックなので③を飛ばし④で圧縮整形する。
    let tab = TerminalTab.alone(cwd: "/tmp")
    tab.surface.currentPwd = "/Users/me/proj/src/app"
    tab.surface.title = "/Users/me/proj/src/app"  // Ghostty の pwd フォールバックと同値
    XCTAssertEqual(
      tab.displayTitle(workspaceRoot: "/Users/me/proj"), "p/s/app",
      "title == currentPwd（pwd フォールバック）は ③ にせず ④ で圧縮")
  }

  func testDisplayTitleKeepsAppTitleDifferingFromPwd() {
    // 本物のアプリタイトル（pwd と異なる）は③としてそのまま採用する。
    let tab = TerminalTab.alone(cwd: "/tmp")
    tab.surface.currentPwd = "/Users/me/proj/src/app"
    tab.surface.title = "vim"
    XCTAssertEqual(
      tab.displayTitle(workspaceRoot: "/Users/me/proj"), "vim",
      "title != currentPwd は本物のアプリタイトル → ③")
  }

  /// 4 段優先順位（明示 > 会話名 > OSC > cwd 派生）と、`derivedTitle` が明示を除いた ②→③→④ を返す契約。
  func testDisplayAndDerivedTitleFollowFourTierPrecedence() {
    let tab = TerminalTab.alone(cwd: "/Users/me/proj/src")
    let id = SessionEvent.Agent(command: "claude", sessionId: "s-1")
    setReportedState(tab, "working", command: "claude", sessionId: "s-1")
    tab.surface.title = "✳ raw"
    tab.applySessionTitle(.found("会話名"), for: id)

    XCTAssertEqual(tab.displayTitle(workspaceRoot: "/Users/me/proj"), "会話名", "② 会話名が ③ OSC より優先")
    tab.explicitTitle = "手動名"
    XCTAssertEqual(tab.displayTitle(workspaceRoot: "/Users/me/proj"), "手動名", "① 明示が ② 会話名より優先")
    XCTAssertEqual(
      tab.derivedTitle(workspaceRoot: "/Users/me/proj"), "会話名",
      "derivedTitle（⌘R プレースホルダ）は明示を除いた ② 会話名を返す")

    tab.explicitTitle = ""
    XCTAssertEqual(tab.displayTitle(workspaceRoot: "/Users/me/proj"), "会話名", "空明示は ② 会話名へ戻る")
    tab.applySessionTitle(.absent, for: id)
    XCTAssertEqual(tab.displayTitle(workspaceRoot: "/Users/me/proj"), "✳ raw", "会話名不在で ③ OSC へ降りる")
  }

  /// `applySessionTitle` は同一性一致時のみ無害化して反映し、`.unavailable` は既存値を維持、
  /// `explicitTitle`・`sessionTitle` とも実変化時のみ `onTitleChange` を鳴らす。
  func testApplySessionTitleGuardsIdentityPreservesUnavailableAndNotifiesOnRealChange() {
    let tab = TerminalTab.alone(cwd: "/tmp")
    let current = SessionEvent.Agent(command: "claude", sessionId: "s-1")
    let stale = SessionEvent.Agent(command: "claude", sessionId: "s-old")
    setReportedState(tab, "working", command: "claude", sessionId: "s-1")

    var fired = 0
    tab.onTitleChange = { fired += 1 }

    tab.applySessionTitle(.found("stale"), for: stale)
    XCTAssertNil(tab.sessionTitle, "不一致な同一性の遅延結果は捨てる")
    XCTAssertEqual(fired, 0)

    tab.applySessionTitle(.found("  \u{202E}Title\nLine  "), for: current)
    XCTAssertEqual(tab.sessionTitle, "Title Line")
    XCTAssertEqual(fired, 1)

    tab.applySessionTitle(.found("Title Line"), for: current)
    tab.applySessionTitle(.unavailable, for: current)
    XCTAssertEqual(tab.sessionTitle, "Title Line", ".unavailable は既存会話名を維持する")
    XCTAssertEqual(fired, 1, "同値・.unavailable では通知しない")

    tab.applySessionTitle(.found("\u{202E}\t "), for: current)
    XCTAssertNil(tab.sessionTitle, "無害化後空は nil へ退避する")
    XCTAssertEqual(fired, 2)

    tab.explicitTitle = "pin"
    tab.explicitTitle = "pin"
    XCTAssertEqual(fired, 3, "explicitTitle は実変化時のみ通知する")
  }

  /// 終了（`clear`）・別 CLI／別 ID 切替・休眠 `unresolved` では `.closed` 通知の後に会話名と残留 OSC を
  /// まとめて 1 回の通知で消去し、初回起動・初回 ID 確定・続報・休眠破棄・`recordDetached` では消さない。
  func testSessionTransitionClearsTitlesAfterClosedAndPreservesOtherwise() {
    let id1 = SessionEvent.Agent(command: "claude", sessionId: "s-1")
    for action in [
      AgentHookReport(agent: "claude", state: "clear"),
      AgentHookReport(agent: "codex", state: "working", sessionId: "c-1"),
      AgentHookReport(agent: "claude", state: "working", sessionId: "s-2"),
    ] {
      let tab = TerminalTab.alone(cwd: "/tmp")
      setReportedState(tab, "working", command: "claude", sessionId: "s-1")
      tab.surface.title = "✳ old"
      tab.applySessionTitle(.found("Old Chat"), for: id1)

      var closedTitle: String?
      var titleFires = 0
      tab.onIdentityTransition = { transition in
        if case .closed = transition { closedTitle = tab.displayTitle(workspaceRoot: nil) }
      }
      tab.onTitleChange = { titleFires += 1 }
      tab.applyReport(action)

      XCTAssertEqual(closedTitle, "Old Chat", ".closed 記録時点では旧会話名が生きている")
      XCTAssertNil(tab.sessionTitle)
      XCTAssertEqual(tab.surface.title, "")
      XCTAssertEqual(titleFires, 1, "会話名と OSC の両消去を 1 回の通知にまとめる")
    }

    // 休眠 unresolved も .closed の後にまとめて消去する。
    let dormant = TerminalTab.alone(
      restoring: TabState(
        cwd: "/tmp", agent: AgentSession(command: "claude", sessionId: "s-1"), explicitTitle: nil),
      resumeSpawn: { _, _ in nil })
    dormant.surface.title = "✳ dormant"
    dormant.applySessionTitle(.found("Dormant Chat"), for: id1)
    var unresolvedTitle: String?
    var dormantFires = 0
    dormant.onIdentityTransition = { transition in
      if case .closed(_, origin: .unresolved, _) = transition {
        unresolvedTitle = dormant.displayTitle(workspaceRoot: nil)
      }
    }
    dormant.onTitleChange = { dormantFires += 1 }
    // 休眠宛の報告破棄では消えない。
    dormant.applyReport(AgentHookReport(agent: "codex", state: "working", sessionId: "x"))
    XCTAssertEqual(dormant.sessionTitle, "Dormant Chat")
    dormant.recordMaterializationStarted()
    XCTAssertEqual(unresolvedTitle, "Dormant Chat")
    XCTAssertNil(dormant.sessionTitle)
    XCTAssertEqual(dormant.surface.title, "")
    XCTAssertEqual(dormantFires, 1)

    // 初回起動・初回 sessionId 確定・続報・recordDetached ではタイトルを消さない。
    let fresh = TerminalTab.alone(cwd: "/tmp")
    fresh.surface.title = "pre-osc"
    setReportedState(fresh, "working", command: "claude", sessionId: nil)
    XCTAssertEqual(fresh.surface.title, "pre-osc", "初回起動で起動直前の OSC を消さない")
    setReportedState(fresh, "working", command: "claude", sessionId: "s-1")
    XCTAssertEqual(fresh.surface.title, "pre-osc", "初回 ID 確定で消さない")
    fresh.applySessionTitle(.found("Active"), for: id1)
    setReportedState(fresh, "done", command: "claude", sessionId: "s-1")
    fresh.recordDetached(origin: .gesture)
    XCTAssertEqual(fresh.sessionTitle, "Active", "続報と recordDetached は会話名を消さない")
  }

  // MARK: - tabState（復元単位）

  func testTabStateCarriesCwdSessionAndExplicitTitle() {
    let tab = TerminalTab.alone(cwd: "/tmp")
    tab.surface.currentPwd = "/work"
    tab.explicitTitle = "api"
    let session = AgentSession(command: "claude", sessionId: "s-1")
    setReportedState(tab, "idle", sessionId: "s-1")
    XCTAssertEqual(
      tab.tabState(), TabState(cwd: "/work", agent: session, explicitTitle: "api"))
  }

  func testTabStateOmitsSessionWithoutId() {
    let tab = TerminalTab.alone(cwd: "/tmp")
    setReportedState(tab, "working")  // sessionId 未確定
    XCTAssertNil(tab.tabState().agent, "resume 不能な同一性は書かない")
  }

  func testRestoringStateSeedsDormantSlotAndTitle() {
    let state = TabState(
      cwd: "/work", agent: AgentSession(command: "claude", sessionId: "s-1"), explicitTitle: "api")
    let tab = TerminalTab.alone(restoring: state, resumeSpawn: { _, _ in nil })
    XCTAssertEqual(tab.surface.initialCwd, "/work")
    XCTAssertEqual(tab.explicitTitle, "api")
    XCTAssertTrue(tab.isDormant)
    XCTAssertFalse(tab.activated)
  }
}
