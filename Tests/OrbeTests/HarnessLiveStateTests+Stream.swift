import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// `HarnessStreamLiveActivity.derive` の全分岐・確認ドック裏稼働判定・`.waitingChild` 子孫整列・
/// `HarnessStreamModel` の軽量差分更新および稼働系 4 状態集計（`workingSessionIds`）を守る。
extension HarnessLiveStateTests {
  /// 確認ドック展開時の裏稼働判定（許可待ち自身を除外した `.working` / `.connecting` の有無・最小 `startedAt`）と
  /// 非ライブ時の `.hidden` を検証する。
  func testLiveActivityDeriveInquiryDockBackgroundWorkAndNonLiveHidden() {
    let t1 = Date(timeIntervalSince1970: 100)
    let t2 = Date(timeIntervalSince1970: 200)
    let permInquiry = HarnessInquiry(
      id: "inq-1", sessionId: "s2",
      kind: .permission(HarnessPermissionInquiry(toolCallId: "tc1", title: "rm", options: [])))
    let s1 = makeSummary(id: "s1", seq: 1, parentId: nil, state: .waitingChild)
    let s2Perm = makeSummary(id: "s2", seq: 2, parentId: "s1", role: "worker", state: .permission)
    let s3Done = makeSummary(id: "s3", seq: 3, parentId: "s1", role: "tester", state: .done)
    let s4Working = makeSummary(id: "s4", seq: 4, parentId: "s1", role: "coder", state: .working)
    let s5Connecting = makeSummary(
      id: "s5", seq: 5, parentId: "s1", role: "rev", state: .connecting, isConnected: false)

    let nonLive = HarnessStreamLiveActivity.derive(
      .init(
        isLive: false, activeDisplayedSessionId: "s1", sessions: [s1, s4Working],
        inquiries: [], displayedWaits: [],
        liveProgressById: [
          "s4": HarnessSessionLiveProgress(
            sessionId: "s4", phase: .runningTool, tool: nil, turnStartedAt: t1)
        ],
        displayedThoughtExcerpt: nil))
    XCTAssertEqual(nonLive, .hidden)

    let permOnly = HarnessStreamLiveActivity.derive(
      .init(
        isLive: true, activeDisplayedSessionId: "s1", sessions: [s1, s2Perm, s3Done],
        inquiries: [permInquiry], displayedWaits: [.child("s2")],
        liveProgressById: [
          "s1": HarnessSessionLiveProgress(
            sessionId: "s1", phase: .waitingChild, tool: nil, turnStartedAt: t1),
          "s2": HarnessSessionLiveProgress(
            sessionId: "s2", phase: .idle, tool: nil, turnStartedAt: nil),
        ],
        displayedThoughtExcerpt: nil))
    XCTAssertEqual(permOnly.mode, .hidden)
    XCTAssertFalse(permOnly.hasBackgroundWork)
    XCTAssertEqual(permOnly.displayedPhase, .waitingChild)

    let withBg = HarnessStreamLiveActivity.derive(
      .init(
        isLive: true, activeDisplayedSessionId: "s1",
        sessions: [s1, s2Perm, s3Done, s4Working, s5Connecting],
        inquiries: [permInquiry], displayedWaits: [.child("s2")],
        liveProgressById: [
          "s4": HarnessSessionLiveProgress(
            sessionId: "s4", phase: .runningTool,
            tool: HarnessLiveToolDetail(verb: "Bash", summary: "swift test"), turnStartedAt: t2),
          "s5": HarnessSessionLiveProgress(
            sessionId: "s5", phase: .connecting, tool: nil, turnStartedAt: t1),
        ],
        displayedThoughtExcerpt: nil))
    XCTAssertTrue(withBg.hasBackgroundWork)
    XCTAssertEqual(withBg.backgroundWorkingSessions.map(\.id), ["s4", "s5"])
    XCTAssertEqual(withBg.startedAt, t1, "裏稼働帯の startedAt は裏稼働群の最小 turnStartedAt")
    if case .backgroundWorking(let chips, let started) = withBg.mode {
      XCTAssertEqual(chips.map(\.id), ["s4", "s5"])
      XCTAssertEqual(started, t1)
    } else {
      XCTFail("確認ドック展開中の裏稼働モードが .backgroundWorking ではない")
    }
  }

  /// 確認ドック非展開時に非稼働セッション（完了済み子）を閲覧中でも、別セッションが能動実行中なら
  /// `.backgroundWorking` を返す。
  func testLiveActivityInspectingDoneChildShowsBackgroundWorking() {
    let t2 = Date(timeIntervalSince1970: 200)
    let s1 = makeSummary(id: "s1", seq: 1, parentId: nil, state: .waitingChild)
    let s3Done = makeSummary(id: "s3", seq: 3, parentId: "s1", role: "tester", state: .done)
    let s4Working = makeSummary(id: "s4", seq: 4, parentId: "s1", role: "coder", state: .working)
    let inspectingDone = HarnessStreamLiveActivity.derive(
      .init(
        isLive: true, activeDisplayedSessionId: "s3", sessions: [s1, s3Done, s4Working],
        inquiries: [], displayedWaits: [],
        liveProgressById: [
          "s3": HarnessSessionLiveProgress(
            sessionId: "s3", phase: .completed, tool: nil, turnStartedAt: nil),
          "s4": HarnessSessionLiveProgress(
            sessionId: "s4", phase: .streaming, tool: nil, turnStartedAt: t2),
        ],
        displayedThoughtExcerpt: nil))
    XCTAssertEqual(inspectingDone.displayedPhase, .completed)
    if case .backgroundWorking(let chips, let started) = inspectingDone.mode {
      XCTAssertEqual(chips.map(\.id), ["s4"])
      XCTAssertEqual(started, t2)
    } else {
      XCTFail("非稼働子閲覧中でも他稼働があれば .backgroundWorking になる")
    }
  }

  /// `.waitingChild` 時は「全子孫の能動実行 ∪ `waits` 直下子（組保留の完了子を含む）」を重複排除し、
  /// 稼働系 4 状態を `seq` 昇順 → 非稼働系を `seq` 昇順に整列する。
  func testLiveActivityWaitingChildrenCollectsDescendantsAndSortsWorkingFirst() {
    let tParent = Date(timeIntervalSince1970: 500)
    let s1 = makeSummary(id: "s1", seq: 1, parentId: nil, state: .waitingChild)
    let s2DoneHeld = makeSummary(id: "s2", seq: 2, parentId: "s1", role: "a", state: .done)
    let s3WaitingChild = makeSummary(
      id: "s3", seq: 3, parentId: "s1", role: "b", state: .waitingChild)
    let s4GrandWorking = makeSummary(
      id: "s4", seq: 4, parentId: "s3", role: "c", state: .working)
    let s5Working = makeSummary(id: "s5", seq: 5, parentId: "s1", role: "d", state: .working)
    let s6UnrelatedDone = makeSummary(id: "s6", seq: 6, parentId: "s1", role: "e", state: .done)

    let activity = HarnessStreamLiveActivity.derive(
      .init(
        isLive: true, activeDisplayedSessionId: "s1",
        sessions: [s6UnrelatedDone, s5Working, s4GrandWorking, s3WaitingChild, s2DoneHeld, s1],
        inquiries: [], displayedWaits: [.child("s2"), .child("s3"), .child("s5")],
        liveProgressById: [
          "s1": HarnessSessionLiveProgress(
            sessionId: "s1", phase: .waitingChild, tool: nil, turnStartedAt: tParent),
          "s4": HarnessSessionLiveProgress(
            sessionId: "s4", phase: .runningTool,
            tool: HarnessLiveToolDetail(verb: "Read", summary: "A.swift"), turnStartedAt: tParent),
        ],
        displayedThoughtExcerpt: nil))

    guard case .waitingChildren(let children, let startedAt) = activity.mode else {
      return XCTFail("waitingChild 時は .waitingChildren になる")
    }
    XCTAssertEqual(startedAt, tParent)
    // 稼働系（s3: waitingChild, s4: working 孫, s5: working）が seq 昇順、非稼働系（s2: 組保留 done）が末尾。s6 は対象外。
    XCTAssertEqual(children.map(\.id), ["s3", "s4", "s5", "s2"])
    XCTAssertEqual(
      children[1].tool, HarnessLiveToolDetail(verb: "Read", summary: "A.swift"))
  }

  /// `HarnessStreamModel` の `workingSessionIds` が稼働系 4 状態のみを `seq` 昇順で返し、
  /// `.permission` / `.waitingUser` / 静止状態を除外する。
  func testStreamModelWorkingSessionIdsMatchesFourWorkingStates() {
    let sessions: [HarnessStreamSessionSummary] = [
      makeSummary(id: "s1", seq: 1, parentId: nil, state: .waitingChild),
      makeSummary(id: "s2", seq: 2, parentId: "s1", state: .working),
      makeSummary(id: "s3", seq: 3, parentId: "s1", state: .connecting, isConnected: false),
      makeSummary(id: "s4", seq: 4, parentId: "s1", state: .waitingParent),
      makeSummary(id: "s5", seq: 5, parentId: "s1", state: .permission),
      makeSummary(id: "s6", seq: 6, parentId: "s1", state: .waitingUser),
      makeSummary(id: "s7", seq: 7, parentId: "s1", state: .done),
      makeSummary(id: "s8", seq: 8, parentId: "s1", state: .idle),
    ]
    let model = HarnessStreamModel.preview(screenMode: .stream(banner: nil), sessions: sessions)
    XCTAssertEqual(model.workingSessionIds, ["s1", "s2", "s3", "s4"])
  }

  /// 実 `HarnessHub` + `HarnessTabBody` + `HarnessStreamModel` 結合で、親閲覧中の非表示子のツール切替が
  /// 確定履歴を再構築せず `liveActivity` へ反映され、無変化チャンクでは再代入されない。
  func testStreamModelUpdatesLiveActivityFromHiddenChildWithoutRebuildingCommitted() throws {
    let dir = TestScratch.caseDir
    let gate = dir.appendingPathComponent("stream-child-gate").path
    let script = try makeChildToolGateScript(named: "stream_child.py", gatePath: gate)
    let provider = StubHarnessContextProvider()
    provider.registerRole(
      HarnessRoleDefinition(
        identity: HarnessRoleIdentity(name: "worker", source: .user),
        prompt: "work", allowedSkills: [], allowedRoles: [],
        assignment: HarnessRoleAssignment(kind: .claude, model: nil)))

    let registry = HarnessHubRegistry()
    defer {
      FileManager.default.createFile(atPath: gate, contents: Data())
      Support.shutdownAll(registry)
    }

    let hub = try Support.awaitMain {
      try await registry.openNew(
        Support.makeOptions(
          kind: .codex,
          launcher: { kind in
            if kind == .codex {
              return HarnessAdapterCommand(
                executable: HarnessTestSupport.fakeACPPath,
                arguments: ["--cli-style", "codex"],
                environment: ["PATH": "/usr/bin:/bin"])
            }
            return HarnessAdapterCommand(
              executable: script, arguments: [], environment: ["PATH": "/usr/bin:/bin"])
          },
          contextProvider: provider))
    }

    let body = HarnessTabBody(
      conversationId: try XCTUnwrap(UUID(uuidString: hub.conversationId)),
      cwd: dir.path, hostView: HarnessTabHostView(), binding: .fresh())
    defer { body.detachForClose() }
    let stream = HarnessStreamModel(body: body)
    body.onChange = { [weak stream] change in
      MainActor.assumeIsolated { stream?.handleBodyChange(change) }
    }
    body.attachHub(hub)

    let startChild = try Support.toolLine("Agent", ["role": "worker", "prompt": "GO"])
    hub.submitHuman(startChild)

    pumpMain(
      until: {
        if case .waitingChildren(let chips, _) = stream.liveActivity.mode {
          return chips.first?.id == "s2"
            && chips.first?.tool == HarnessLiveToolDetail(verb: "Bash", summary: "swift build")
        }
        return false
      },
      "親閲覧中に非表示子 s2 の実行中ツールが liveActivity へ反映される")

    // 非表示子 s2 の実行中ツール更新中は親の確定履歴・閲覧中セッションが変わらない。
    XCTAssertEqual(stream.activeDisplayedSessionId, "s1")
    FileManager.default.createFile(atPath: gate, contents: Data())
    Support.waitForOutcomes(in: hub, sessionId: "s1", atLeast: 2)
    XCTAssertEqual(stream.liveActivity.displayedPhase, .completed)
    XCTAssertEqual(stream.liveActivity.mode, .hidden)
  }

  // MARK: - Helpers

  private func makeSummary(
    id: String,
    seq: Int,
    parentId: String?,
    role: String? = nil,
    state: HarnessSessionState,
    isConnected: Bool = true
  ) -> HarnessStreamSessionSummary {
    HarnessStreamSessionSummary(
      id: id, seq: seq, kind: .claude, parentId: parentId, role: role,
      roleSource: role == nil ? nil : .user, model: "claude-opus-4-6", state: state,
      isConnected: isConnected)
  }

  private func makeChildToolGateScript(named name: String, gatePath: String) throws -> String {
    let gateLit = HarnessEngineTests.jsonLiteral(gatePath)
    let lines: [String] = [
      "import json, os, sys, time",
      HarnessTestSupport.signalSafeStdinReader,
      "def send(obj): print(json.dumps(obj), flush=True)",
      "def upd(sid, u): send({'jsonrpc':'2.0','method':'session/update','params':{'sessionId':sid,'update':u}})",
      "caps = {'sessionCapabilities':{'resume':{},'systemPrompt':{}}}",
      "init_res = {'protocolVersion':1,'agentInfo':{'name':'s-py','version':'1'},'agentCapabilities':caps}",
      "mo = \(HarnessTestSupport.defaultModeConfigOptionPython)",
      "for line in iter_stdin_lines():",
      "  msg = json.loads(line)",
      "  m, mid = msg.get('method'), msg.get('id')",
      "  if m == 'initialize': send({'jsonrpc':'2.0','id':mid,'result':init_res})",
      "  elif m in ('session/new','session/resume'):",
      "    sid = msg.get('params',{}).get('sessionId','cs1')",
      "    send({'jsonrpc':'2.0','id':mid,'result':{'sessionId':sid,'configOptions':[mo]}})",
      "  elif m == 'session/prompt':",
      "    sid = msg['params']['sessionId']",
      "    u = {'sessionUpdate':'tool_call','toolCallId':'t1','title':'swift build',",
      "         'kind':'execute','status':'in_progress'}",
      "    upd(sid, u)",
      "    while not os.path.exists(\(gateLit)): time.sleep(0.01)",
      "    upd(sid, {'sessionUpdate':'tool_call_update','toolCallId':'t1','status':'completed'})",
      "    upd(sid, {'sessionUpdate':'agent_message_chunk','content':{'type':'text','text':'child-ok'}})",
      "    send({'jsonrpc':'2.0','id':mid,'result':{'stopReason':'end_turn'}})",
    ]
    return try HarnessTestSupport.makePythonScript(named: name, body: lines.joined(separator: "\n"))
  }
}
