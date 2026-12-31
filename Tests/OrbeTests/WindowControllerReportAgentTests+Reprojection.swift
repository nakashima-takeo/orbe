import OrbeTerminalWire
import XCTest

@testable import Orbe

extension WindowControllerReportAgentTests {

  private func flushDelivered(_ wc: WindowController) {
    wc.flushChrome()
    wc.session.attention.refresh()
  }

  func testWaitingReportsUpdateThePillWithoutAnotherNotification() throws {
    let (wc, tab) = try makeControllerAndTab()
    XCTAssertNil(wc.visibleTab)
    let sound = try XCTUnwrap(wc.soundPlayer as? SoundPlayerFake)

    func report(_ message: AgentMessage?) throws -> AttentionStore.Transient {
      wc.deliverReport(
        tab: tab, report: AgentHookReport(agent: "claude", state: "waiting", message: message))
      flushDelivered(wc)
      XCTAssertEqual(sound.played.map(\.event), [.waiting])
      return try XCTUnwrap(wc.attentionStore.transient)
    }

    let arrival = try report(nil)
    XCTAssertEqual(arrival.row?.source, .tab(tab.id))
    XCTAssertEqual(arrival.row?.state, "waiting")
    XCTAssertNil(arrival.row?.message)

    let first = AgentMessage(text: "計画の承認待ち", source: "notification")
    let second = AgentMessage(text: "実行の承認待ち", source: "notification")
    let question = AgentMessage(text: "どの環境を使用しますか", source: "tool")
    for (message, expected) in [
      (first, first), (second, second), (question, question), (first, question),
    ] {
      let pill = try report(message)
      XCTAssertEqual(pill.row?.message, expected.text, message.text)
      XCTAssertEqual(pill.row, wc.attentionStore.listRows.first, message.text)
      XCTAssertFalse(pill.retracted, message.text)
      XCTAssertEqual(pill.arrivedAt, arrival.arrivedAt, message.text)
      XCTAssertEqual(pill.expiresAt, arrival.expiresAt, message.text)
    }
  }

  func testWaitingToIdleRetractsAttentionAndMovesTopBarWithoutNewNotification() throws {
    let (wc, tab) = try makeControllerAndTab()
    let sound = try XCTUnwrap(wc.soundPlayer as? SoundPlayerFake)
    wc.deliverReport(
      tab: tab,
      report: AgentHookReport(
        agent: "claude", state: "waiting", sessionId: nil,
        message: AgentMessage(text: "q")))
    flushDelivered(wc)
    let played = sound.played.count

    wc.deliverReport(tab: tab, report: AgentHookReport(agent: "claude", state: "idle"))
    flushDelivered(wc)

    XCTAssertEqual(sound.played.count, played, "idle への変化で新しい音は鳴らさない")
    XCTAssertTrue(wc.attentionStore.rows.isEmpty)
    XCTAssertEqual(wc.statusModel.rollup.map(\.state), ["idle"])
    XCTAssertEqual(wc.statusModel.rollup.map(\.count), [1])
    XCTAssertEqual(wc.attentionStore.transient?.retracted, true)
  }

  func testTransientWithdrawnWhenDoneConsumedToIdle() throws {
    let window = OrbeWindowFake()
    let (wc, tab) = try makeControllerAndTab(window: window)
    wc.deliverReport(
      tab: tab,
      report: AgentHookReport(
        agent: "claude", state: "done", sessionId: nil, message: AgentMessage(text: "d")))
    flushDelivered(wc)
    XCTAssertNotNil(wc.attentionStore.transient, "前提: 背面なので done のピルが立つ")

    window.isKey = true
    XCTAssertEqual(tab.agentState, "idle", "前提: 前面復帰で見ているタブの done が消費された")
    flushDelivered(wc)
    XCTAssertEqual(wc.attentionStore.transient?.retracted, true)
  }

  func testTransientNotFiredForDormantWorkspaceTab() throws {
    let (wc, dormantTab) = try makeControllerAndDormantTab()
    XCTAssertFalse(wc.window.isKeyWindow, "前提: 背面（非 key）なので見ているタブの抑制は効かない")
    let sound = try XCTUnwrap(wc.soundPlayer as? SoundPlayerFake)

    wc.deliverReport(
      tab: dormantTab,
      report: AgentHookReport(
        agent: "claude", state: "waiting", sessionId: nil,
        message: AgentMessage(text: "q")))
    XCTAssertNil(wc.attentionStore.transient, "休眠 workspace のタブでは②を立てない")

    flushDelivered(wc)
    XCTAssertTrue(wc.attentionStore.rows.isEmpty, "一覧にも出ない（立てる側と同じ集合）")
    XCTAssertTrue(sound.played.isEmpty, "音も鳴らさない（出所を辿れない音になる）")
  }

  func testTransientDwellReadsOriginWorkspaceOverride() throws {
    let (wc, tabs) = try makeControllerAndTwoActivatedWorkspaces()
    wc.settingsStore.applyGlobal(SettingChange(SettingKeys.menuBarNotificationDuration, 20))
    var originOverride = SettingsLayer()
    originOverride[SettingKeys.menuBarNotificationDuration] = 120
    wc.workspaces[0].settingsOverride = originOverride
    var activeOverride = SettingsLayer()
    activeOverride[SettingKeys.menuBarNotificationDuration] = 60
    wc.workspaces[1].settingsOverride = activeOverride
    XCTAssertTrue(wc.current === wc.workspaces[1], "前提: アクティブは発信元でない方")

    wc.deliverReport(
      tab: tabs[0],
      report: AgentHookReport(
        agent: "claude", state: "waiting", sessionId: nil,
        message: AgentMessage(text: "q")))

    let transient = try XCTUnwrap(wc.attentionStore.transient)
    XCTAssertEqual(
      transient.expiresAt.timeIntervalSince(transient.arrivedAt), 120, accuracy: 0.001,
      "アクティブ側（60）でなく発信元 workspace の上書き（120）で滞留が決まる")
  }
}
