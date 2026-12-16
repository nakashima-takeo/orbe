import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// `HarnessStreamLiveActivity.derive` の全分岐・確認ドック裏稼働判定・`.waitingChild` 子孫整列・
/// 稼働系 4 状態集計（`workingSessionIds`・ログ行ドット）・プレビューフォールバックを守る。
extension HarnessLiveStateTests {
  /// 確認ドック展開時の裏稼働判定（許可待ち自身を状態に関わらず除外した `.working` / `.connecting` の有無・
  /// 質問待ちのみでの裏稼働なし・最小 `startedAt`）と非ライブ時の `.hidden` を検証する。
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

    verifyInquiryOnlyHasNoBackgroundWork(
      parent: s1, doneChild: s3Done, permInquiry: permInquiry, t1: t1)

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
    XCTAssertEqual(
      withBg.mode, .backgroundWorking(sessions: withBg.backgroundWorkingSessions, startedAt: t1))
  }

  private func verifyInquiryOnlyHasNoBackgroundWork(
    parent: HarnessStreamSessionSummary,
    doneChild: HarnessStreamSessionSummary,
    permInquiry: HarnessInquiry,
    t1: Date
  ) {
    let questionInquiry = HarnessInquiry(
      id: "inq-q", sessionId: "s2",
      kind: .question(questions: [
        HarnessUserQuestion(question: "確認", header: "h", options: [], multiSelect: false)
      ]))
    struct InquiryOnlyCase {
      let label: String
      let summary: HarnessStreamSessionSummary
      let inquiry: HarnessInquiry
    }
    let cases: [InquiryOnlyCase] = [
      .init(
        label: "permission",
        summary: makeSummary(id: "s2", seq: 2, parentId: "s1", role: "w", state: .permission),
        inquiry: permInquiry),
      .init(
        label: "permission-working",
        summary: makeSummary(id: "s2", seq: 2, parentId: "s1", role: "w", state: .working),
        inquiry: permInquiry),
      .init(
        label: "question",
        summary: makeSummary(id: "s2", seq: 2, parentId: "s1", role: "w", state: .waitingUser),
        inquiry: questionInquiry),
    ]
    for item in cases {
      let result = HarnessStreamLiveActivity.derive(
        .init(
          isLive: true, activeDisplayedSessionId: "s1",
          sessions: [parent, item.summary, doneChild],
          inquiries: [item.inquiry], displayedWaits: [.child("s2")],
          liveProgressById: [
            "s1": HarnessSessionLiveProgress(
              sessionId: "s1", phase: .waitingChild, tool: nil, turnStartedAt: t1),
            "s2": HarnessSessionLiveProgress(
              sessionId: "s2", phase: .idle, tool: nil, turnStartedAt: nil),
          ],
          displayedThoughtExcerpt: nil))
      XCTAssertEqual(result.mode, .hidden, "\(item.label): 問い合わせ対象のみなら裏稼働なし")
      XCTAssertFalse(result.hasBackgroundWork, "\(item.label): hasBackgroundWork == false")
      XCTAssertEqual(
        result.displayedPhase, .waitingChild, "\(item.label): displayedPhase は独立導出")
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
    let t2 = Date(timeIntervalSince1970: 200)
    let s1Idle = makeSummary(id: "s1", seq: 1, parentId: nil, state: .idle)
    let s3Done = makeSummary(id: "s3", seq: 3, parentId: "s1", role: "tester", state: .done)
    let s4Working = makeSummary(id: "s4", seq: 4, parentId: "s1", role: "coder", state: .working)

    let inspectingDone = HarnessStreamLiveActivity.derive(
      .init(
        isLive: true, activeDisplayedSessionId: "s3", sessions: [s1Idle, s3Done, s4Working],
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

  /// 全 10 状態のセッションに対して、ステータス行の `workingSessionIds`（稼働系 4 状態のみ `seq` 昇順）・
  /// ログ行のセッションドット（`agentStarted` の状態分類）・プレビューフォールバック導出が一致することを守る。
  func testStreamModelWorkingSessionIdsAndLogDotsMatchFourWorkingStates() {
    let sessions: [HarnessStreamSessionSummary] = [
      makeSummary(id: "s10", seq: 10, parentId: "s1", state: .idle),
      makeSummary(id: "s9", seq: 9, parentId: "s1", state: .failed),
      makeSummary(id: "s8", seq: 8, parentId: "s1", state: .cancelled),
      makeSummary(id: "s7", seq: 7, parentId: "s1", state: .done),
      makeSummary(id: "s6", seq: 6, parentId: "s1", state: .waitingUser),
      makeSummary(id: "s5", seq: 5, parentId: "s1", state: .permission),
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

    XCTAssertEqual(model.workingSessionIds, ["s1", "s2", "s3", "s4"])
    let logDots: [HarnessStreamLogItem.DotKind] = model.displayedCommittedItems.compactMap { item in
      if case .log(let log) = item.kind { return log.dot }
      return nil
    }
    XCTAssertEqual(
      logDots,
      [.working, .working, .working, .waiting, .waiting, .done, .warning, .failure, .idle],
      "ログ行セッションドットが稼働 4 状態・入力待ち 2 状態・完了・中断（警告）・失敗・休止と一致する")

    // liveProgressBySession 未指定のプレビューでも pending から思考フェーズと抜粋をフォールバック導出する。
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
