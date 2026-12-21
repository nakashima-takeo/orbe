import Foundation
import XCTest

@testable import Orbe

/// 回復待ち・全候補枯渇の停止の上端バナー（優先順位・文言・操作）を守る。
///
/// 壊れると何が起きるか: 子の回復待ちに親画面から気づけず開けない、待機を止める操作が無い、
/// 停止の通知が回復待ちを隠す、確認待ち中にモデル選択操作が露出する。
extension HarnessStreamStateAndMappingTests {
  private static let bannerNow = Date(timeIntervalSince1970: 1_800_000_000)

  private func waitingSummary(
    _ id: String, seq: Int, parentId: String?, role: String? = nil, inMinutes: Int?
  ) -> HarnessStreamSessionSummary {
    HarnessStreamSessionSummary(
      id: id, seq: seq, kind: .codex, parentId: parentId, role: role,
      roleSource: role == nil ? nil : .user, model: "gpt-5.4", state: .waitingRecovery,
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

  /// 親の回復待ちは停止の操作付きで最優先に示し、子の回復待ちは最も早く回復する子を代表に、親画面からはその子を
  /// 開く操作を添える。対象の子を見ているときは開く操作を出さない。
  func testRecoveryWaitBannerPriorityAndActions() {
    let rootIdle = makeSummary(id: "s1", seq: 1, parentId: nil)
    let early = waitingSummary("s2", seq: 2, parentId: "s1", role: "implementer", inMinutes: 42)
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

  /// 回復待ちの子の役割名は、プラグイン修飾の最長（129 B）でも途中を切らずに示す。
  func testRecoveryWaitBannerKeepsLongestQualifiedRoleName() throws {
    let segment = String(repeating: "a", count: HarnessIdentifier.maxSegmentBytes)
    let longest = "\(segment):\(segment)"
    let model = bannerModel(sessions: [
      makeSummary(id: "s1", seq: 1, parentId: nil),
      waitingSummary("s2", seq: 2, parentId: "s1", role: longest, inMinutes: 42),
    ])
    XCTAssertTrue(try XCTUnwrap(text(model.liveFallbackBanner)).contains("（\(longest)）"))
  }

  /// 親の即停止の通知は回復待ちが無いときだけ示し、閉じる操作とモデルの選び直しを持つ。
  func testExhaustedStopBannerYieldsToRecoveryWaits() {
    let detail = HarnessFallbackExhaustedDetail(
      earliestRecoveryAtMs: HarnessConversationPersistence.millis(
        Self.bannerNow.addingTimeInterval(42 * 60)),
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

    // 確認待ち中は回復待ち／停止バナーのモデル選択操作を抑止する。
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
