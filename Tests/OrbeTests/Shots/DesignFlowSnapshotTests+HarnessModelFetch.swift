import AppKit
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

/// `⌘M` のモデル候補取得（取得中・失敗・取得後）と、利用枠ごとのサブ見出し・積評価の減光・超過枠表示・
/// ブロック理由併存および狭幅での見出し自動縮退。
extension DesignFlowSnapshotTests {
  func testHarnessModelFetchFlow() throws {
    let scene = HarnessModelFetchScene()
    let palette = scene.palette!
    let anchor = HarnessPopoverShotAnchor(stream: scene.stream, kind: .model)
    var narrowCard: HarnessModelFetchNarrowCard?
    try flow(
      "harness_model_fetch_flow", size: NSSize(width: 920, height: 680),
      render: {
        harnessModelFetchStage(
          scene: scene, palette: palette, anchor: anchor, narrowCard: narrowCard)
      },
      until: { narrowCard != nil || anchor.isShown }, appearances: [true, false],
      steps: harnessModelFetchSteps(
        scene: scene, palette: palette, setNarrowCard: { narrowCard = $0 }))
  }

  @ViewBuilder
  private func harnessModelFetchStage(
    scene: HarnessModelFetchScene,
    palette: HarnessModelPaletteModel,
    anchor: HarnessPopoverShotAnchor,
    narrowCard: HarnessModelFetchNarrowCard?
  ) -> some View {
    if let narrowCard {
      ZStack {
        Color.theme.bgBase
        GlassPanel(level: .popup, cornerRadius: Theme.Layout.harnessPopoverRadius) {
          HarnessModelPopoverCard(model: narrowCard.palette, maxHeight: 420)
            .frame(width: narrowCard.width)
        }
      }
      .environment(\.chromeTranslucency, ChromeTranslucency())
      .environment(\.localization, LocalizationStore(language: narrowCard.language))
      .environment(\.chromeFontResolver, ChromeFontResolver())
    } else {
      HarnessPopoverShotStage(stream: scene.stream, anchor: anchor) {
        HarnessModelPopoverCard(model: palette, maxHeight: $0)
      }
    }
  }

  private func harnessModelFetchSteps(
    scene: HarnessModelFetchScene,
    palette: HarnessModelPaletteModel,
    setNarrowCard: @escaping (HarnessModelFetchNarrowCard?) -> Void
  ) -> [(label: String, action: () -> Void)] {
    let probe = scene.probeStore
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
    return [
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
    ]
      + harnessModelFetchNarrowSteps(
        scene: scene, palette: palette, setNarrowCard: setNarrowCard)
  }

  private func harnessModelFetchNarrowSteps(
    scene: HarnessModelFetchScene,
    palette: HarnessModelPaletteModel,
    setNarrowCard: @escaping (HarnessModelFetchNarrowCard?) -> Void
  ) -> [(label: String, action: () -> Void)] {
    [
      (
        "blocked_header_with_fetch",
        {
          palette.query = ""
          scene.clearOptions(for: .codex)
          scene.parentHandoffBlocker = .pendingInquiries
          palette.sync()
        }
      ),
      (
        "narrow_compact_header",
        {
          setNarrowCard(
            HarnessModelFetchNarrowCard(
              palette: scene.makePalette(language: .en), language: .en, width: 300))
        }
      ),
      (
        "narrow_truncated_meta_en",
        {
          setNarrowCard(
            HarnessModelFetchNarrowCard(
              palette: scene.makePalette(language: .en), language: .en,
              width: Theme.Layout.harnessPopoverMinWidth))
        }
      ),
    ]
  }
}

private struct HarnessModelFetchNarrowCard {
  let palette: HarnessModelPaletteModel
  let language: Language
  let width: CGFloat
}
