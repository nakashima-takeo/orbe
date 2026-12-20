import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// `HarnessStreamLiveActivity.derive` の全分岐・確認待ち中の非表示・裏稼働の自セッション除外・
/// `.waitingChild` 子孫整列・稼働系 5 状態集計（`workingSessionIds`）・静かな確定ドット・プレビュー導出を守る。
extension HarnessLiveStateTests {
  /// 確認待ち中は他セッションが稼働中でも進行中表示を `.hidden` に保つこと（`displayedPhase` は独立導出）、
  /// および非ライブ時の `.hidden` を検証する。
  func testLiveActivityDeriveInquiryDockHidesLiveStatusAndNonLiveHidden() {
    let t1 = Date(timeIntervalSince1970: 100)
    let t2 = Date(timeIntervalSince1970: 200)
    let permInquiry = HarnessInquiry(
      id: "inq-1", sessionId: "s2",
      kind: .permission(HarnessPermissionInquiry(toolCallId: "tc1", title: "rm", options: [])))
    let questionInquiry = HarnessInquiry(
      id: "inq-q", sessionId: "s2",
      kind: .question(questions: [
        HarnessUserQuestion(question: "確認", header: "h", options: [], multiSelect: false)
      ]))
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

    for (label, inquiry) in [("permission", permInquiry), ("question", questionInquiry)] {
      let withBg = HarnessStreamLiveActivity.derive(
        .init(
          isLive: true, activeDisplayedSessionId: "s1",
          sessions: [s1, s2Perm, s3Done, s4Working, s5Connecting],
          inquiries: [inquiry], displayedWaits: [.child("s2")],
          liveProgressById: [
            "s1": HarnessSessionLiveProgress(
              sessionId: "s1", phase: .waitingChild, tool: nil, turnStartedAt: t1),
            "s4": HarnessSessionLiveProgress(
              sessionId: "s4", phase: .runningTool,
              tool: HarnessLiveToolDetail(verb: "Bash", summary: "swift test"), turnStartedAt: t2),
            "s5": HarnessSessionLiveProgress(
              sessionId: "s5", phase: .connecting, tool: nil, turnStartedAt: t1),
          ],
          displayedThoughtExcerpt: nil))
      XCTAssertEqual(withBg.mode, .hidden, "\(label): 確認待ち中は裏稼働セッションがあっても進行中表示を出さない")
      XCTAssertFalse(withBg.showsInline)
      XCTAssertFalse(withBg.isBackgroundWorking)
      XCTAssertEqual(
        withBg.displayedPhase, .waitingChild, "\(label): displayedPhase は独立導出")
    }
  }

  /// 確認ドック非展開時の `.active`（思考中のみ抜粋採用・生成中のみ `isDisplayedStreaming`）・
  /// 非稼働セッション閲覧中の `.backgroundWorking`・全静止 `.hidden` を検証する。
  func testLiveActivityActivePhaseThoughtFilterAndNonWorkingBackgroundFallback() {
    let t1 = Date(timeIntervalSince1970: 100)
    let s1Working = makeSummary(id: "s1", seq: 1, parentId: nil, state: .working)
    let tool = HarnessLiveToolDetail(verb: "Bash", summary: "swift test")

    let thinking = HarnessStreamLiveActivity.derive(
      .init(
        isLive: true, activeDisplayedSessionId: "s1", sessions: [s1Working], inquiries: [],
        displayedWaits: [],
        liveProgressById: [
          "s1": HarnessSessionLiveProgress(
            sessionId: "s1", phase: .thinking, tool: nil, turnStartedAt: t1)
        ],
        displayedThoughtExcerpt: "設計を確認"))
    XCTAssertEqual(
      thinking.mode,
      .active(phase: .thinking, tool: nil, thoughtExcerpt: "設計を確認", startedAt: t1))
    XCTAssertFalse(thinking.isDisplayedStreaming)

    let streaming = HarnessStreamLiveActivity.derive(
      .init(
        isLive: true, activeDisplayedSessionId: "s1", sessions: [s1Working], inquiries: [],
        displayedWaits: [],
        liveProgressById: [
          "s1": HarnessSessionLiveProgress(
            sessionId: "s1", phase: .streaming, tool: nil, turnStartedAt: t1)
        ],
        displayedThoughtExcerpt: "残存抜粋"))
    XCTAssertEqual(
      streaming.mode, .active(phase: .streaming, tool: nil, thoughtExcerpt: nil, startedAt: t1),
      "thinking 以外の能動フェーズでは thoughtExcerpt を載せない")
    XCTAssertTrue(streaming.isDisplayedStreaming)

    let runningTool = HarnessStreamLiveActivity.derive(
      .init(
        isLive: true, activeDisplayedSessionId: "s1", sessions: [s1Working], inquiries: [],
        displayedWaits: [],
        liveProgressById: [
          "s1": HarnessSessionLiveProgress(
            sessionId: "s1", phase: .runningTool, tool: tool, turnStartedAt: t1)
        ],
        displayedThoughtExcerpt: "残存抜粋"))
    XCTAssertEqual(
      runningTool.mode,
      .active(phase: .runningTool, tool: tool, thoughtExcerpt: nil, startedAt: t1))

    verifyNonWorkingBackgroundAndIdleHidden()
  }

  private func verifyNonWorkingBackgroundAndIdleHidden() {
    let t1 = Date(timeIntervalSince1970: 100)
    let t2 = Date(timeIntervalSince1970: 200)
    let t3 = Date(timeIntervalSince1970: 300)
    let s1Idle = makeSummary(id: "s1", seq: 1, parentId: nil, state: .idle)
    let s2WaitChild = makeSummary(
      id: "s2", seq: 2, parentId: "s1", role: "lead", state: .waitingChild)
    let s3Done = makeSummary(id: "s3", seq: 3, parentId: "s1", role: "tester", state: .done)
    let s4Working = makeSummary(id: "s4", seq: 4, parentId: "s1", role: "coder", state: .working)
    let s5Connecting = makeSummary(
      id: "s5", seq: 5, parentId: "s1", role: "rev", state: .connecting, isConnected: false)
    let s6Recovering = makeSummary(
      id: "s6", seq: 6, parentId: "s1", role: "retry", state: .waitingRecovery, isConnected: false)
    let s7WaitParent = makeSummary(
      id: "s7", seq: 7, parentId: "s1", role: "sub", state: .waitingParent)

    let inspectingDone = HarnessStreamLiveActivity.derive(
      .init(
        isLive: true, activeDisplayedSessionId: "s3",
        sessions: [
          s7WaitParent, s6Recovering, s5Connecting, s4Working, s3Done, s2WaitChild, s1Idle,
        ],
        inquiries: [], displayedWaits: [],
        liveProgressById: [
          "s3": HarnessSessionLiveProgress(
            sessionId: "s3", phase: .completed, tool: nil, turnStartedAt: nil),
          "s4": HarnessSessionLiveProgress(
            sessionId: "s4", phase: .streaming, tool: nil, turnStartedAt: t2),
          "s5": HarnessSessionLiveProgress(
            sessionId: "s5", phase: .connecting, tool: nil, turnStartedAt: t1),
          "s6": HarnessSessionLiveProgress(
            sessionId: "s6", phase: .waitingRecovery, tool: nil, turnStartedAt: t3),
        ],
        displayedThoughtExcerpt: nil))
    XCTAssertEqual(inspectingDone.displayedPhase, .completed)
    if case .backgroundWorking(let chips, let started) = inspectingDone.mode {
      XCTAssertEqual(
        chips.map(\.id), ["s4", "s5", "s6"],
        "isActiveExecution の 3 状態のみ抽出し seq 昇順に並べる（waitingChild / waitingParent 等は除外）")
      XCTAssertEqual(started, t1, "複数裏稼働セッションの最小 turnStartedAt を経過時刻起点にする")
    } else {
      XCTFail("非稼働子閲覧中でも他稼働があれば .backgroundWorking になる")
    }

    let idleAll = HarnessStreamLiveActivity.derive(
      .init(
        isLive: true, activeDisplayedSessionId: "s1", sessions: [s1Idle, s3Done], inquiries: [],
        displayedWaits: [],
        liveProgressById: [
          "s1": HarnessSessionLiveProgress(
            sessionId: "s1", phase: .completed, tool: nil, turnStartedAt: nil)
        ],
        displayedThoughtExcerpt: nil))
    XCTAssertEqual(idleAll.mode, .hidden)
    XCTAssertEqual(idleAll.displayedPhase, .completed)
  }

  /// `.waitingChild` 時は「全子孫の能動実行 ∪ `waits` 直下子のうち稼働系 5 状態」を重複排除し、
  /// `seq` 昇順に整列する（組保留の完了子や非稼働の待ち・失敗子は稼働一覧へ含めない）。
  func testLiveActivityWaitingChildrenCollectsWorkingDescendantsAndActiveWaitsOnly() {
    let tParent = Date(timeIntervalSince1970: 500)
    let s1 = makeSummary(id: "s1", seq: 1, parentId: nil, state: .waitingChild)
    let s2DoneHeld = makeSummary(id: "s2", seq: 2, parentId: "s1", role: "a", state: .done)
    let s3WaitingChild = makeSummary(
      id: "s3", seq: 3, parentId: "s1", role: "b", state: .waitingChild)
    let s4GrandWorking = makeSummary(
      id: "s4", seq: 4, parentId: "s3", role: "c", state: .working)
    let s5Working = makeSummary(id: "s5", seq: 5, parentId: "s1", role: "d", state: .working)
    let s6WaitingParent = makeSummary(
      id: "s6", seq: 6, parentId: "s1", role: "e", state: .waitingParent)
    let s7Permission = makeSummary(id: "s7", seq: 7, parentId: "s1", role: "f", state: .permission)
    let s8Failed = makeSummary(id: "s8", seq: 8, parentId: "s1", role: "g", state: .failed)
    let s9UnrelatedDone = makeSummary(id: "s9", seq: 9, parentId: "s1", role: "h", state: .done)

    let activity = HarnessStreamLiveActivity.derive(
      .init(
        isLive: true, activeDisplayedSessionId: "s1",
        sessions: [
          s9UnrelatedDone, s8Failed, s7Permission, s6WaitingParent, s5Working, s4GrandWorking,
          s3WaitingChild, s2DoneHeld, s1,
        ],
        inquiries: [],
        displayedWaits: [
          .child("s2"), .child("s3"), .child("s5"), .child("s6"), .child("s7"), .child("s8"),
        ],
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
    // 稼働系（s3: waitingChild, s4: working 孫, s5: working, s6: waitingParent）のみ seq 昇順。
    // 組保留の完了子 s2・非稼働 waits（s7: permission, s8: failed）・無関係 s9 は除外。
    XCTAssertEqual(children.map(\.id), ["s3", "s4", "s5", "s6"])
  }

  /// 閲覧中セッションの `liveProgress` が非能動の瞬間でも、`backgroundWorking` へ自分自身を含めないことを守る。
  func testLiveActivityBackgroundWorkingExcludesActiveDisplayedSession() {
    let t1 = Date(timeIntervalSince1970: 100)
    let s1Working = makeSummary(id: "s1", seq: 1, parentId: nil, state: .working)
    let s2Working = makeSummary(id: "s2", seq: 2, parentId: "s1", role: "worker", state: .working)

    let onlySelf = HarnessStreamLiveActivity.derive(
      .init(
        isLive: true, activeDisplayedSessionId: "s1", sessions: [s1Working], inquiries: [],
        displayedWaits: [],
        liveProgressById: [
          "s1": HarnessSessionLiveProgress(
            sessionId: "s1", phase: .idle, tool: nil, turnStartedAt: t1)
        ],
        displayedThoughtExcerpt: nil))
    XCTAssertEqual(onlySelf.mode, .hidden, "自分自身を別セッション裏稼働として出さない")

    let withOther = HarnessStreamLiveActivity.derive(
      .init(
        isLive: true, activeDisplayedSessionId: "s1", sessions: [s1Working, s2Working],
        inquiries: [], displayedWaits: [],
        liveProgressById: [
          "s1": HarnessSessionLiveProgress(
            sessionId: "s1", phase: .idle, tool: nil, turnStartedAt: t1),
          "s2": HarnessSessionLiveProgress(
            sessionId: "s2", phase: .streaming, tool: nil, turnStartedAt: t1),
        ],
        displayedThoughtExcerpt: nil))
    guard case .backgroundWorking(let sessions, _) = withOther.mode else {
      return XCTFail("他の稼働セッションだけ裏稼働へ出す")
    }
    XCTAssertEqual(sessions.map(\.id), ["s2"], "表示中セッション自身 s1 を裏稼働一覧から除外する")
  }

  /// 全 11 状態のセッションに対して、ツールバーの `workingSessionIds`（稼働系 5 状態のみ `seq` 昇順）・
  /// 委譲ステップの静かな確定ドット（動的子状態へ依存しない）・プレビューの進捗導出が一致することを守る。
  func testStreamModelWorkingSessionIdsAndStaticDelegateDotsCoverAllElevenStates() {
    let sessions: [HarnessStreamSessionSummary] = [
      makeSummary(id: "s11", seq: 11, parentId: "s1", state: .idle),
      makeSummary(id: "s10", seq: 10, parentId: "s1", state: .failed),
      makeSummary(id: "s9", seq: 9, parentId: "s1", state: .cancelled),
      makeSummary(id: "s8", seq: 8, parentId: "s1", state: .done),
      makeSummary(id: "s7", seq: 7, parentId: "s1", state: .waitingUser),
      makeSummary(id: "s6", seq: 6, parentId: "s1", state: .permission),
      makeSummary(id: "s5", seq: 5, parentId: "s1", state: .waitingRecovery, isConnected: false),
      makeSummary(id: "s4", seq: 4, parentId: "s1", state: .waitingParent),
      makeSummary(id: "s3", seq: 3, parentId: "s1", state: .connecting, isConnected: false),
      makeSummary(id: "s2", seq: 2, parentId: "s1", state: .working),
      makeSummary(id: "s1", seq: 1, parentId: nil, state: .waitingChild),
    ]
    let model = HarnessStreamModel.preview(
      screenMode: .stream(banner: nil),
      sessions: sessions,
      entriesBySession: [
        "s1": sessions.filter { $0.id != "s1" }.sorted { $0.seq < $1.seq }.map {
          .agentStarted(
            .init(
              child: $0.id, childKind: .claude, role: "r", roleSource: .user, skill: nil,
              group: nil, model: nil, assigned: false))
        }
      ],
      pendingBySession: ["s2": [.thought(text: "\nプレビュー思考\n2行目")]])

    XCTAssertEqual(model.workingSessionIds, ["s1", "s2", "s3", "s4", "s5"])
    let stepDots = model.displayedItems.workGroups.first?.steps.map(\.log.dot) ?? []
    XCTAssertEqual(
      stepDots,
      Array(repeating: .done, count: 10),
      "委譲ステップは動的な子セッション状態へ依存せず静かな確定ドット（.done）で揃う")

    // プレビューは pending から思考フェーズと抜粋を導出する。
    model.inspectSession("s2")
    XCTAssertEqual(
      model.liveActivity.mode,
      .active(phase: .thinking, tool: nil, thoughtExcerpt: "プレビュー思考", startedAt: nil))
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
}
