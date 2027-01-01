import Foundation
import OrbeJobCore
import OrbeRemoteWire
import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class PushSenderTests: OrbeTestCase {
  let user = UserPresenceFake()
  let clock = ManualClock()
  private(set) var session: SessionController!
  private(set) var push: PushFixture!
  private(set) var phone: RemoteDevice!

  override func setUpWithError() throws {
    try super.setUpWithError()
    session = .started(tabs: 5, user: user, clock: clock.makeTimers().clock)
    session.attention.screenDidChange(ScreenVisibility(isKey: true))
    push = try PushFixture(session)
    phone = try push.register()
  }

  override func tearDown() {
    push?.stop()
    (push, session, phone) = (nil, nil, nil)
    super.tearDown()
  }

  var tabs: [WorkspaceTab] { session.current.tabs }

  func tabId(of sent: APNsFake.Sent?) throws -> Int? { try XCTUnwrap(sent).message().orbe.tabId }

  func testEveryAgentIsPushedForItsWaitAndForItsReply() throws {
    let macId = try XCTUnwrap(push.mac.access.contents?.macId)
    let storedUntil = Int(RemoteMac.date.timeIntervalSince1970) + 24 * 60 * 60
    for (index, agent) in ["claude", "codex", "agy"].enumerated() {
      let tab = tabs[index + 1]
      setReportedState(
        tab, "waiting", message: AgentMessage(text: "approve Bash: git push"), command: agent)
      if agent == "claude" { clock.advance(by: 2) }
      let since = RemoteTimestamp(try XCTUnwrap(tab.agentStatus).stateChangedAt).milliseconds
      let waiting = try XCTUnwrap(push.sent(index * 2 + 1).last)
      var message = try waiting.message()
      XCTAssertEqual(
        message.aps,
        PushPresentation(
          body: "エージェントが入力を待っています", sound: "default", interruptionLevel: .timeSensitive))
      XCTAssertEqual(
        message.orbe,
        PushSubject(
          macId: macId, kind: .waiting, tabId: tab.id, requestId: "tab-\(tab.id)-\(since)",
          details: message.orbe.details))
      XCTAssertEqual(
        try waiting.details(for: phone),
        PushDetails(
          macName: "書斎の Mac", workspace: "main", agent: agent, heading: "approve Bash: git push"))
      XCTAssertEqual(waiting.header("apns-expiration"), "\(storedUntil)")

      setReportedState(tab, "done", message: AgentMessage(text: "終わりました"), command: agent)
      let done = try XCTUnwrap(push.sent(index * 2 + 2).last)
      message = try done.message()
      XCTAssertEqual(
        message.aps,
        PushPresentation(body: "エージェントのターンが終わりました", sound: nil, interruptionLevel: .active))
      XCTAssertEqual(
        message.orbe,
        PushSubject(macId: macId, kind: .done, tabId: tab.id, details: message.orbe.details))
      XCTAssertEqual(
        try done.details(for: phone),
        PushDetails(
          macName: "書斎の Mac", workspace: "main", agent: agent,
          stateChangedAt: RemoteTimestamp(try XCTUnwrap(tab.agentStatus).stateChangedAt)))
      XCTAssertEqual(done.header("apns-expiration"), "0")

      for sent in [waiting, done] {
        XCTAssertEqual(
          sent.request.url?.absoluteString, "https://api.sandbox.push.apple.com/3/device/a1b2c3")
        XCTAssertEqual(sent.request.httpMethod, "POST")
        XCTAssertEqual(sent.header("apns-topic"), "dev.orbe.ios")
        XCTAssertEqual(sent.header("apns-push-type"), "alert")
        XCTAssertEqual(sent.header("apns-priority"), "10")
        XCTAssertEqual(
          sent.header("apns-collapse-id"), "\(macId.bytes.base64URL)-t\(tab.id)")
        XCTAssertEqual(try sent.keyId(), "AB12CD34EF")
        let body = String(bytes: sent.body, encoding: .utf8) ?? ""
        for secret in ["git push", "書斎の Mac"] {
          XCTAssertFalse(body.contains(secret), "\(secret)が、暗号化しない部分にある")
        }
      }
    }
  }

  func testAFirstInputFailureWhileAwayIsPushedAndCanBeReadWithoutAConversation() throws {
    let sound = try XCTUnwrap(session.attention.soundPlayer as? SoundPlayerFake)
    let events = TabEventRecorder(session)
    defer { events.teardown() }
    func send() throws -> WorkspaceTab {
      try XCTUnwrap(session.launchHarnessTab(workspaceIndex: 0, cwd: nil, firstInput: "依頼")).tab
    }

    let seen = try send()
    XCTAssertEqual(
      events.take(), [.state("done", seen.id, message: "接続に失敗しました"), .state("clear", seen.id)])
    XCTAssertNil(seen.agentState)
    XCTAssertNil(session.attention.list.transient)
    XCTAssertTrue(sound.played.isEmpty)
    XCTAssertTrue(session.pushNotices.isEmpty)

    user.pass(UserPresence.awayDelay)
    let unread = try send()
    let row = try XCTUnwrap(session.controlRemoteState().tabs.first { $0.tabId == unread.id })
    XCTAssertEqual(row.agentState, "done")
    XCTAssertEqual(row.message, "接続に失敗しました")
    XCTAssertEqual(row.acceptsInstruction, false)
    let request = SendInstructionRequest(tabId: unread.id, text: "次の依頼", requestId: UUID())
    XCTAssertThrowsError(try session.controlSendInstruction(request)) {
      XCTAssertEqual(($0 as? ControlError)?.code, -32000)
    }
    XCTAssertEqual(sound.played.map(\.event), [.done])
    XCTAssertEqual(session.attention.list.transient?.row?.source, .tab(unread.id))
    let sent = try XCTUnwrap(push.sent(1).first)
    let message = try sent.message()
    XCTAssertEqual(message.orbe.kind, "done")
    XCTAssertEqual(message.orbe.tabId, unread.id)
    XCTAssertEqual(
      message.aps,
      PushPresentation(body: "エージェントの接続に失敗しました", sound: nil, interruptionLevel: .active))
    XCTAssertEqual(sent.header("apns-expiration"), "0")
    XCTAssertEqual(
      sent.header("apns-collapse-id"), "\(message.orbe.macId.bytes.base64URL)-t\(unread.id)")
    let details = try sent.details(for: phone)
    XCTAssertNil(details.heading)
    XCTAssertEqual(details.stateChangedAt, try XCTUnwrap(row.stateChangedAt))
    let body = try XCTUnwrap(String(bytes: sent.body, encoding: .utf8))
    for text in ["依頼", "書斎の Mac"] {
      XCTAssertFalse(body.contains(text), "通知の平文に「\(text)」が含まれています")
    }

    let read = try session.controlMarkRead(
      MarkReadRequest(tabId: unread.id, stateChangedAt: XCTUnwrap(row.stateChangedAt)))
    XCTAssertEqual(read.outcome, .read)
    XCTAssertNil(unread.agentState)
    let cleared = try XCTUnwrap(session.controlRemoteState().tabs.first { $0.tabId == unread.id })
    XCTAssertNil(cleared.agentState)
    XCTAssertNil(cleared.stateChangedAt)
    XCTAssertNil(cleared.message)
    XCTAssertTrue(session.pushNotices.isEmpty)
  }

  func testARepeatedUnreadConnectFailureEmitsANewStateNoticeAndPushWithTheNewTimestamp() throws {
    let sound = try XCTUnwrap(session.attention.soundPlayer as? SoundPlayerFake)
    let events = TabEventRecorder(session)
    defer { events.teardown() }
    let untrusted = try TempGitRepo(name: "untrusted-retry")
    user.pass(UserPresence.awayDelay)

    let tab = try XCTUnwrap(
      session.launchHarnessTab(workspaceIndex: 0, cwd: untrusted.root, firstInput: "依頼")
    ).tab
    let body = try XCTUnwrap(tab.harnessBody)
    let firstAt = try XCTUnwrap(body.connectFailureStateChangedAt)
    XCTAssertEqual(tab.agentStatus?.stateChangedAt, firstAt)
    XCTAssertEqual(events.take(), [.state("done", tab.id, message: "接続に失敗しました")])
    XCTAssertEqual(sound.played.map(\.event), [.done])
    let firstSent = try XCTUnwrap(push.sent(1).last)
    XCTAssertEqual(try firstSent.details(for: phone).stateChangedAt, RemoteTimestamp(firstAt))

    let secondAt = firstAt.addingTimeInterval(60)
    body.now = { secondAt }
    try HarnessEngineTestSupport.stageBundledOrbeMcp()
    session.settingsStore.applyGlobal(
      SettingChange(
        SettingKeys.harnessAdapterCommandClaude,
        "'\(HarnessTestSupport.fakeACPPath)' --cli-style claude"))
    _ = session.reconcileHarnessTabsAfterChange(
      .adapterCommandChanged(kind: .claude, scope: .global, workspaceId: session.current.id))

    XCTAssertEqual(body.connectFailureStateChangedAt, secondAt)
    XCTAssertEqual(tab.agentStatus?.stateChangedAt, secondAt)
    XCTAssertEqual(events.take(), [.state("done", tab.id, message: "接続に失敗しました")])
    XCTAssertEqual(sound.played.map(\.event), [.done, .done])
    let secondSent = try XCTUnwrap(push.sent(2).last)
    XCTAssertEqual(try secondSent.details(for: phone).stateChangedAt, RemoteTimestamp(secondAt))
  }

  func testTheWatchedTabIsPushedOnlyOnceTheUserLeavesIt() throws {
    let (shown, other) = (tabs[0], tabs[1])
    setReportedState(shown, "waiting", command: "codex")
    setReportedState(other, "waiting", command: "codex")
    XCTAssertEqual(try tabId(of: push.sent(1).last), other.id)
    user.change { $0.isLocked = true }
    XCTAssertEqual(try tabId(of: push.sent(2).last), shown.id)

    user.change { $0 = UserPresence.Reading() }
    setReportedState(shown, "working", command: "codex")
    user.pass(5)
    setReportedState(shown, "done", command: "codex")
    setReportedState(tabs[2], "done", command: "codex")
    XCTAssertEqual(try tabId(of: push.sent(3).last), tabs[2].id, "見ているタブの完了を送った")
    user.pass(UserPresence.awayDelay)
    let left = push.sent(4).last
    XCTAssertEqual(try tabId(of: left), shown.id)
    XCTAssertEqual(try left?.message().orbe.kind, "done")

    user.change { $0 = UserPresence.Reading() }
    setReportedState(shown, "working", command: "codex")
    setReportedState(shown, "done", command: "codex")
    XCTAssertEqual(shown.agentState, "idle", "前提")
    XCTAssertFalse(
      session.pushNotices.contains { $0.source == .tab(shown.id) }, "読んだ完了を送ろうとする")
  }

  func testAWaitIsPushedOnceEvenWhenOrbeAndTheAppComeBack() throws {
    setReportedState(tabs[1], "waiting", command: "codex")
    let first = try XCTUnwrap(push.sent(1).last?.message().orbe.requestId)
    push.awaitRecord { $0.sent == [first] }
    XCTAssertEqual(push.push?.lastSentAt, RemoteTimestamp(RemoteMac.date))

    let since = try XCTUnwrap(tabs[1].agentStatus).stateChangedAt
    push.reopen()
    clearAgentState(tabs[1])
    pumpMain(until: { session.attention.list.count == 0 }, "前提: つなぎ直す前のタブは、一覧に無い")
    nextTurn()
    setReportedState(tabs[1], "waiting", at: since, command: "codex")
    push.start()
    try push.connect(phone)
    setReportedState(tabs[2], "waiting", command: "codex")
    XCTAssertEqual(try tabId(of: push.sent(2).last), tabs[2].id, "同じ待ちを、もう 1 度送った")

    setReportedState(tabs[1], "working", command: "codex")
    push.awaitRecord { !$0.sent.contains(first) }
    setReportedState(tabs[1], "waiting", command: "codex")
    XCTAssertEqual(try tabId(of: push.sent(3).last), tabs[1].id)
    XCTAssertNotEqual(try push.sent(3).last?.message().orbe.requestId, first)
  }

  func testNothingIsPushedWhileConnectionsAreOffOrAKeyIsMissing() throws {
    push.mac.access.setEnabled(false)
    setReportedState(tabs[1], "waiting", command: "codex")
    pumpMain(until: { session.attention.list.count == 1 }, "一覧に載らない")
    nextTurn()
    try push.keys.delete()
    push.mac.access.setEnabled(true)
    nextTurn()
    try push.keys.importKey(from: PushKeyTests.keyFile("AuthKey_ZZ99ZZ99ZZ.p8"))
    let sent = try XCTUnwrap(push.sent(1).last)
    XCTAssertEqual(try tabId(of: sent), tabs[1].id)
    XCTAssertEqual(try sent.keyId(), "ZZ99ZZ99ZZ", "オフの間か、鍵が無い間に送った")
  }

  func testNothingIsPushedWithoutTheTeam() throws {
    push.stop()
    let withoutTeam = try PushFixture(session, teamId: nil)
    addTeardownBlock { @MainActor in withoutTeam.stop() }
    _ = try withoutTeam.register()
    setReportedState(tabs[1], "waiting", command: "codex")
    pumpMain(until: { session.attention.list.count == 1 }, "一覧に載らない")
    nextTurn()
    withoutTeam.stop()

    let withTeam = try PushFixture(session)
    addTeardownBlock { @MainActor in withTeam.stop() }
    _ = try withTeam.register()
    XCTAssertEqual(try tabId(of: withTeam.sent(1).last), tabs[1].id)
    XCTAssertEqual(withoutTeam.apple.sent.count, 0, "チームが無いのに送った")
  }

  func testAnAppFromTheStoreIsPushedThroughTheProductionServer() throws {
    try push.connect(phone, environment: .production)
    setReportedState(tabs[1], "waiting", command: "codex")
    XCTAssertEqual(
      push.sent(1).last?.request.url?.absoluteString,
      "https://api.push.apple.com/3/device/a1b2c3")
  }

  func testTheLargestNoticeFitsInOneNotification() throws {
    let long = [
      "引用符": String(repeating: "\"", count: 300), "漢字": String(repeating: "漢", count: 300),
      "4 バイトの字": String(repeating: "𠮷", count: 300),
      "絵文字": String(repeating: "👨‍👩‍👧‍👦", count: 300),
      "記号の重なり": "a" + String(repeating: "\u{0301}", count: 5000),
      "制御文字": String(repeating: "\u{1}a", count: 300),
    ]
    let localization = LocalizationStore(language: .ja)
    for (label, text) in long {
      let wait = ConversationWait(
        conversation: UUID(), run: UUID(), job: JobKey(workspace: UUID(), id: text), name: text,
        notify: .always, since: Date())
      let notice = PushNotice(
        id: text, kind: .jobWaiting, stateChangedAt: nil, isConnectFailure: false,
        source: .job(wait),
        requestId: UUID().uuidString,
        isWatched: false, workspaceName: text, agent: "claude", heading: text)
      let request = try notice.request(
        to: phone.pushDestination(), from: UUID(), named: text, at: Date(),
        localization: localization)
      XCTAssertLessThanOrEqual(request.body.count, 4096, label)
      XCTAssertLessThanOrEqual(request.collapseId.utf8.count, 64)
      let subject = try JSONDecoder().decode(PushMessage.self, from: request.body).orbe
      let details = try subject.details.open(from: subject.macId, with: phone.pushKey)
      XCTAssertNil(details.stateChangedAt)
      XCTAssertEqual(subject.runId, wait.run)
      XCTAssertNil(subject.tabId)
      for name in [details.macName, details.workspace, details.job?.jobId, details.job?.name] {
        XCTAssertLessThanOrEqual(name?.count ?? 0, 64, label)
        XCTAssertLessThanOrEqual(name?.utf8.count ?? 0, 256, label)
      }
      XCTAssertEqual(details.heading?.last, "…", label)
    }
  }
}
