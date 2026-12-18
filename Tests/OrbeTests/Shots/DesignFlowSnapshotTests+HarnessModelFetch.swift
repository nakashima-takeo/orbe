import AppKit
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

/// `⌘M` のモデル候補取得（取得中・失敗・取得後）と、利用枠ごとのサブ見出し・積評価の減光・超過枠表示。
extension DesignFlowSnapshotTests {
  func testHarnessModelFetchFlow() throws {
    let scene = HarnessModelFetchScene()
    let palette = scene.palette!
    let probe = scene.probeStore
    let anchor = HarnessPopoverShotAnchor(stream: scene.stream, kind: .model)
    let codexGate = AsyncGate()
    let agyGate = AsyncGate()
    scene.provider.gates.set([codexGate])
    scene.provider.outcomes.set([.codex: .failed("codex-acp の応答がタイムアウトしました。")])
    let fetched = HarnessModelChoice(
      configId: "model", currentValue: "gpt-5.4",
      options: [
        HarnessACPSelectOption(value: "gpt-5.4", name: "gpt-5.4"),
        HarnessACPSelectOption(value: "gpt-5.4-mini", name: "gpt-5.4-mini"),
      ])
    try flow(
      "harness_model_fetch_flow", size: NSSize(width: 920, height: 680),
      render: {
        HarnessPopoverShotStage(stream: scene.stream, anchor: anchor) {
          HarnessModelPopoverCard(model: palette, maxHeight: $0)
        }
      },
      until: { anchor.isShown }, appearances: [true, false],
      steps: [
        ("open", {}),
        ("codex_fetching", { scene.beginFetch(.codex, force: false) }),
        ("codex_failed", { scene.finishFetch(.codex, releasing: codexGate) }),
        (
          "codex_fetched",
          {
            scene.provider.outcomes.mutate { $0[.codex] = .fetched(choice: fetched, origin: .acp) }
            palette.fetchModels(for: .codex, force: false)
            pumpMain(until: { probe.cacheRevision > 0 })
            palette.sync()
          }
        ),
        (
          "agy_refetching",
          {
            scene.provider.gates.set([agyGate])
            palette.query = "agy"
            scene.beginFetch(.agy, force: true)
          }
        ),
        ("agy_refetch_failed", { scene.finishFetch(.agy, releasing: agyGate) }),
        (
          "plans_exhausted",
          {
            palette.query = ""
            scene.exhaustPlans()
            palette.sync()
          }
        ),
        ("plans_exhausted_agy", { palette.query = "agy" }),
      ])
  }
}
