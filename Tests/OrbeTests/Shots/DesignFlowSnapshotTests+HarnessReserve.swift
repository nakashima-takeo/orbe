import AppKit
import SwiftUI
import XCTest

@testable import Orbe

/// Usage ポップオーバーの温存トグルと、フッター帯・`⌘M` の連動（温存 → 減光・`温存中`）。
extension DesignFlowSnapshotTests {
  func testHarnessUsageReserveFlow() throws {
    let size = NSSize(width: 920, height: 680)
    let reserve = HarnessPreviewReserveState(
      reserved: [HarnessQuotaPoolKey(kind: .agy, poolId: "gemini")])
    let store = DesignSceneFixtures.harnessPreviewUsageStore()
    let stream = DesignSceneFixtures.harnessUsageStreamModel(
      usageStore: store, fallbackPolicy: reserve.reader)
    let usage = DesignSceneFixtures.harnessUsagePopoverModel(stream: stream)
    let model = DesignSceneFixtures.harnessModelPopoverModel(
      usageStore: store, policy: reserve.reader)
    let anchor = HarnessPopoverShotAnchor(stream: stream, kind: .usage)
    var showsPopover = true
    try flow(
      "harness_usage_reserve_flow", size: size,
      render: {
        HarnessPopoverShotStage(stream: stream, anchor: anchor) { maxHeight in
          if !showsPopover {
            EmptyView()
          } else if anchor.kind == .model {
            HarnessModelPopoverCard(model: model, maxHeight: maxHeight)
          } else {
            HarnessUsagePopoverCard(model: usage, maxHeight: maxHeight)
          }
        }
      },
      until: { anchor.isShown }, appearances: [true, false],
      steps: [
        ("usage_open", {}),
        (
          "reserve_claude",
          {
            reserve.reader.setReserved(
              true, HarnessQuotaPoolKey(kind: .claude, poolId: HarnessQuotaPool.claudeBasePoolId))
          }
        ),
        ("footer_reserved", { showsPopover = false }),
        (
          "model_dimmed",
          {
            showsPopover = true
            anchor.kind = .model
            model.sync()
          }
        ),
      ])
  }
}

/// 撮影用の温存状態。トグルで集合を書き換え、本番と同じく単一シグナルを進める。
@MainActor
final class HarnessPreviewReserveState {
  let signals = HarnessFallbackPolicySignals()
  private(set) var reserved: Set<HarnessQuotaPoolKey>
  private let conditions: HarnessFallbackConditions

  init(
    reserved: Set<HarnessQuotaPoolKey>,
    conditions: HarnessFallbackConditions = HarnessFallbackConditions(
      threshold: .percent95, overagePolicy: .never)
  ) {
    self.reserved = reserved
    self.conditions = conditions
  }

  var reader: HarnessFallbackPolicyReader {
    HarnessFallbackPolicyReader(
      signals: signals,
      readConditions: { [conditions] in conditions },
      reservedPools: { [unowned self] in reserved },
      canEditReserve: { true },
      setReserved: { [unowned self] isReserved, key in
        if isReserved { reserved.insert(key) } else { reserved.remove(key) }
        signals.bump()
      })
  }
}
