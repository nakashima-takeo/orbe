import Foundation
import XCTest

@testable import Orbe

extension HarnessStreamStateAndMappingTests {
  private static let bannerNow = Date(timeIntervalSince1970: 1_800_000_000)

  private func waitingSummary(
    _ id: String, seq: Int, parentId: String?, agent: String? = nil, inMinutes: Int?
  ) -> HarnessStreamSessionSummary {
    HarnessStreamSessionSummary(
      id: id, seq: seq, kind: .codex, parentId: parentId, agent: agent,
      agentSource: agent == nil ? nil : .user, model: "gpt-5.4", state: .waitingRecovery,
      recoveryWait: HarnessRecoveryWaitSnapshot(
        earliestRecoveryAt: inMinutes.map {
          Self.bannerNow.addingTimeInterval(TimeInterval($0 * 60))
        }))
  }

  private func bannerModel(
    sessions: [HarnessStreamSessionSummary],
    inspected: String? = nil,
    stop: HarnessFallbackExhaustedDetail? = nil
  ) -> HarnessStreamModel {
    HarnessStreamModel.preview(
      screenMode: .stream(banner: nil), sessions: sessions, inspectedSessionId: inspected,
      previewNow: Self.bannerNow, rootExhaustedStop: stop,
      localization: LocalizationStore(language: .ja))
  }

  private func text(_ banner: HarnessStreamBanner?) -> String? {
    banner?.message.resolve(with: LocalizationStore(language: .ja), now: Self.bannerNow)
  }

  func testRecoveryWaitBannerPriorityAndActions() {
    let rootIdle = makeSummary(id: "s1", seq: 1, parentId: nil)
    let early = waitingSummary("s2", seq: 2, parentId: "s1", agent: "implementer", inMinutes: 42)
    let late = waitingSummary("s3", seq: 3, parentId: "s1", inMinutes: 90)

    let rootWait = bannerModel(sessions: [
      waitingSummary("s1", seq: 1, parentId: nil, inMinutes: 42), early,
    ])
    XCTAssertEqual(
      rootWait.liveFallbackBanner?.secondaryActions,
      [.openUsagePopover, .selectModel, .interruptConversation])
    XCTAssertEqual(text(rootWait.liveFallbackBanner), "利用枠の回復を待っています（最短 42m・回復後に自動再開）")
    XCTAssertEqual(rootWait.liveFallbackBanner?.isConnecting, true)

    let fromParent = bannerModel(sessions: [rootIdle, late, early])
    XCTAssertEqual(
      fromParent.liveFallbackBanner?.secondaryActions,
      [.inspectSession(sessionId: "s2", label: "s2"), .openUsagePopover, .interruptConversation])
    XCTAssertEqual(
      text(fromParent.liveFallbackBanner), "子セッション s2（implementer）が利用枠の回復を待っています（最短 42m）（ほか 1 件）")

    let viewingChild = bannerModel(sessions: [rootIdle, early], inspected: "s2")
    XCTAssertEqual(
      viewingChild.liveFallbackBanner?.secondaryActions,
      [.openUsagePopover, .interruptConversation])
    XCTAssertEqual(
      text(viewingChild.liveFallbackBanner), "s2（implementer）は利用枠の回復を待っています（最短 42m・回復後に自動再開）")

    let elapsed = bannerModel(sessions: [
      rootIdle, waitingSummary("s2", seq: 2, parentId: "s1", inMinutes: -1),
    ])
    XCTAssertEqual(text(elapsed.liveFallbackBanner), "子セッション s2 が利用枠の回復を待っています（まもなく再確認）")
  }

  func testRecoveryWaitBannerKeepsLongestQualifiedAgentName() throws {
    let segment = String(repeating: "a", count: HarnessIdentifier.maxSegmentBytes)
    let longest = "\(segment):\(segment)"
    let model = bannerModel(sessions: [
      makeSummary(id: "s1", seq: 1, parentId: nil),
      waitingSummary("s2", seq: 2, parentId: "s1", agent: longest, inMinutes: 42),
    ])
    XCTAssertTrue(try XCTUnwrap(text(model.liveFallbackBanner)).contains("（\(longest)）"))
  }

  func testNextTurnFailureBannerPrecedesRecoveryWaitsAndKeepsTheSelectionWhenDismissed() {
    let model = bannerModel(sessions: [
      makeSummary(id: "s1", seq: 1, parentId: nil),
      waitingSummary("s2", seq: 2, parentId: "s1", inMinutes: 10),
    ])
    for (kind, name, failure, expected) in [
      (
        HarnessAgentKind.claude, "sonnet",
        HarnessNextTurnModel.Failure(changesCLI: false, returnsInput: false, stopsTurn: false),
        "sonnet に切り替えられませんでした。続けるには発言を送信してください。"
      ),
      (
        .codex, "gpt-5.4", .init(changesCLI: true, returnsInput: true, stopsTurn: false),
        "codex に接続できませんでした。発言は送信していません。"
      ),
      (
        .claude, "sonnet", .init(changesCLI: false, returnsInput: true, stopsTurn: true),
        "sonnet に切り替えられませんでした。作業は途中で止まり、発言は送信していません。"
      ),
    ] {
      model.previewSource?.nextTurnModel = HarnessNextTurnModel(
        selection: .init(kind: kind, model: .explicit(name)), phase: .failed(failure))
      model.reloadAll()
      XCTAssertEqual(text(model.displayedBanner), expected)
    }

    model.dismissNextTurnFailure()
    XCTAssertEqual(model.nextTurnModel?.phase, .waiting)
    XCTAssertEqual(model.displayedBanner?.tone, .warning, "閉じると子の回復待ちが見える")
  }

  func testExhaustedStopBannerYieldsToRecoveryWaits() {
    let detail = HarnessFallbackExhaustedDetail(
      earliestRecoveryAtMs: Self.bannerNow.addingTimeInterval(42 * 60).millisSince1970,
      candidates: [.init(kind: .claude, model: "opus-4-7", reason: .poolReserved)])
    let rootIdle = makeSummary(id: "s1", seq: 1, parentId: nil)

    let stopped = bannerModel(sessions: [rootIdle], stop: detail)
    let banner = stopped.liveFallbackBanner
    XCTAssertEqual(banner?.tone, .danger)
    XCTAssertEqual(banner?.primaryAction, .selectModel)
    XCTAssertEqual(banner?.secondaryActions, [.openUsagePopover])
    XCTAssertEqual(banner?.dismissAction, .dismissExhaustedStopBanner)
    XCTAssertEqual(text(banner), "すべての候補が温存中または利用不可のため停止しました（最短 42m）")

    let withChildWait = bannerModel(
      sessions: [rootIdle, waitingSummary("s2", seq: 2, parentId: "s1", inMinutes: 10)],
      stop: detail)
    XCTAssertEqual(withChildWait.liveFallbackBanner?.tone, .warning, "回復待ちを停止の通知より優先する")

    stopped.dismissExhaustedStopBanner()
    XCTAssertNil(stopped.liveFallbackBanner)

    let perm = HarnessInquiry(
      id: "p-banner", sessionId: "s1",
      kind: .permission(
        HarnessPermissionInquiry(toolCallId: "tc1", title: "Run", options: [])))
    let waitingDuringInquiry = HarnessStreamModel.preview(
      screenMode: .stream(banner: nil),
      sessions: [waitingSummary("s1", seq: 1, parentId: nil, inMinutes: 42)],
      inquiries: [perm], previewNow: Self.bannerNow,
      localization: LocalizationStore(language: .ja))
    XCTAssertEqual(
      waitingDuringInquiry.liveFallbackBanner?.secondaryActions,
      [.openUsagePopover, .interruptConversation],
      "確認待ち中は回復待ちバナーに .selectModel を出さない")

    let stoppedDuringInquiry = HarnessStreamModel.preview(
      screenMode: .stream(banner: nil),
      sessions: [rootIdle],
      inquiries: [perm], previewNow: Self.bannerNow, rootExhaustedStop: detail,
      localization: LocalizationStore(language: .ja))
    XCTAssertNil(
      stoppedDuringInquiry.liveFallbackBanner?.primaryAction,
      "確認待ち中は停止バナーに .selectModel を出さない")
  }
}
