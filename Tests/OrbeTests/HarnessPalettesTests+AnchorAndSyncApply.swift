import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// カード直結ポップオーバーのアンカー記録（カード外枠と配置を組で記録し、表示中だけ通知する）と、承認ポリシー
/// ポップオーバーの同期確定（ドラフト）の契約を守る。
///
/// 壊れると何が起きるか。ドラフトとストリームを行き来してカードの位置が同じでも配置だけ変わったとき、開いている
/// ポップオーバーが逆向きのまま残る。汎用の記録経路でカードを書き換えて配置と矩形の世代がずれる。ドラフトで
/// 承認ポリシーを選んでも切替中表示が出たまま閉じない。
extension HarnessPalettesTests {
  /// `recordCard` は配置だけの変化でも表示中なら通知し、表示していなければ記録だけする。
  /// 汎用の `record(_:for: .card)` はカードの変化を通知しない。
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

  /// 同期の確定（ドラフト）は切替中表示を出さず、確定と同じターンで閉じる。拒否は閉じずに理由を示す。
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
