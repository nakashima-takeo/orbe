import AppKit
import SwiftUI
import XCTest

@testable import Orbe

/// 発言ジャンプバーの静止画スナップショット（固定ホバーのプレビューカード・着地ハイライト・長大会話・狭幅・極小面）。
extension DesignGallerySnapshotTests {
  func renderHarnessTurnSpineSnapshots(dir: URL) throws {
    let size = NSSize(width: 920, height: 680)
    let hover = DesignSceneFixtures.harnessTurnSpineModel()
    hover.turnSpine.forcedPreviewTurnId = hover.turnSpine.items[3].id
    try writePNG(turnSpineStage(hover), size: size, name: "harness_turn_spine_hover.png", dir: dir)

    let landing = DesignSceneFixtures.harnessTurnSpineModel()
    landing.jumpToTurn(index: 2)
    try writePNG(
      turnSpineStage(landing), size: size, name: "harness_turn_spine_landing.png", dir: dir)

    let long = DesignSceneFixtures.harnessTurnSpineLongModel()
    long.turnSpine.forcedPreviewTurnId = long.turnSpine.items[12].id
    try writePNG(turnSpineStage(long), size: size, name: "harness_turn_spine_long.png", dir: dir)

    let narrow = DesignSceneFixtures.harnessTurnSpineModel()
    narrow.turnSpine.forcedPreviewTurnId = narrow.turnSpine.items[1].id
    try writePNG(
      turnSpineStage(narrow), size: NSSize(width: 640, height: 560),
      name: "harness_turn_spine_narrow.png", dir: dir)

    try writePNG(
      turnSpineStage(DesignSceneFixtures.harnessTurnSpineModel()),
      size: NSSize(width: 500, height: 520), name: "harness_turn_spine_tiny_hidden.png", dir: dir)
  }

  private func turnSpineStage(_ model: HarnessStreamModel) -> some View {
    HarnessTabScreenView(model: model)
      .environment(\.chromeTranslucency, ChromeTranslucency())
      .environment(\.localization, LocalizationStore(language: .ja))
      .environment(\.chromeFontResolver, ChromeFontResolver())
  }
}
