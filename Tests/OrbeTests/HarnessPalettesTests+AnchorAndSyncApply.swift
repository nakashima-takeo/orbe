import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessPalettesTests {
  func testRecordCardNotifiesPlacementChangeOnlyWhileTracking() {
    let host = HarnessPopoverAnchorHost()
    let card = CGRect(x: 10, y: 20, width: 600, height: 120)
    var notified = 0

    host.recordCard(rect: card, placement: .above)
    host.startTracking(.model) { notified += 1 }
    host.recordCard(rect: card, placement: .below)
    pumpMain(until: { notified == 1 }, "配置だけの変化でも表示中なら通知する")
    XCTAssertEqual(host.geometry(for: .model)?.placement, .below)
    XCTAssertEqual(host.geometry(for: .model)?.card, card)

    host.recordCard(rect: card, placement: .below)
    host.record(card.offsetBy(dx: 0, dy: 40), for: .card)
    nextTurn()
    XCTAssertEqual(notified, 1, "同じ組の再記録と汎用の `.card` 記録は通知しない")

    host.stopTracking()
    host.recordCard(rect: card, placement: .above)
    nextTurn()
    XCTAssertEqual(notified, 1, "表示していなければ通知しない")
    XCTAssertEqual(host.placement, .above, "表示していなくても記録は更新する")
  }

  func testApprovalPolicySyncApplyDismissesInSameTurnWithoutSubmitting() throws {
    let state = HarnessApprovalPolicyTargetState(
      kind: .claude, currentPolicy: .auto, blocker: nil, hasRunningNextTurnApprovalSession: false)
    var applied: [HarnessApprovalPolicy] = []
    var result = HarnessSetApprovalPolicyResult.switched(.ask)
    let target = HarnessApprovalPolicyPaletteTarget(
      readState: { state },
      applyPolicy: .sync { policy in
        applied.append(policy)
        return result
      })
    let palette = try XCTUnwrap(
      HarnessApprovalPolicyPaletteModel(
        workspaceId: UUID(), tabId: 1, target: target,
        localization: LocalizationStore(language: .ja)))
    var dismissed = 0
    palette.onDismiss = { dismissed += 1 }

    palette.tap(.ask)
    XCTAssertEqual(applied, [.ask])
    XCTAssertFalse(palette.isSubmitting, "同期確定は切替中表示を出さない")
    XCTAssertEqual(dismissed, 1, "確定と同じターンで閉じる")

    result = .rejected("承認ポリシーを切り替えられませんでした。")
    palette.tap(.never)
    XCTAssertEqual(applied, [.ask, .never])
    XCTAssertEqual(dismissed, 1, "拒否は閉じない")
    XCTAssertEqual(palette.statusBand, .failure("承認ポリシーを切り替えられませんでした。"))
  }
}
