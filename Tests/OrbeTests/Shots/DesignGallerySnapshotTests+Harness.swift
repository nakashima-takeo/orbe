import SwiftUI

@testable import Orbe

/// ハーネス単一ストリーム UI の静止画スナップショット（Dark / Light ペア）。
extension DesignGallerySnapshotTests {
  func renderHarnessSnapshots(dir: URL) throws {
    let size = NSSize(width: 920, height: 680)

    let rootModel = DesignSceneFixtures.harnessRichStreamModel()
    if let diffItem = rootModel.displayedCommittedItems.first(where: { item in
      if case .log(let log) = item.kind { return log.diffStats != nil }
      return false
    }) {
      rootModel.toggleLogExpanded(diffItem.id)
    }
    try writePNG(
      harnessStage(rootModel), size: size, name: "harness_stream_root.png", dir: dir)

    let grandchildModel = DesignSceneFixtures.harnessRichStreamModel(inspectedSessionId: "s6")
    try writePNG(
      harnessStage(grandchildModel), size: size, name: "harness_stream_grandchild.png", dir: dir)

    try writePNG(
      harnessStage(DesignSceneFixtures.harnessAdapterMissingAllModel()),
      size: size, name: "harness_state_adapter_missing_all.png", dir: dir)
    try writePNG(
      harnessStage(DesignSceneFixtures.harnessAdapterMissingKindModel(.codex)),
      size: size, name: "harness_state_adapter_missing_kind.png", dir: dir)
    try writePNG(
      harnessStage(DesignSceneFixtures.harnessConnectingModel()),
      size: size, name: "harness_state_connecting.png", dir: dir)
    try writePNG(
      harnessStage(DesignSceneFixtures.harnessSavedResumeFailedModel()),
      size: size, name: "harness_state_saved_failed.png", dir: dir)
    try writePNG(
      harnessStage(DesignSceneFixtures.harnessFatalWithSnapshotModel()),
      size: size, name: "harness_state_fatal_snapshot.png", dir: dir)
    try writePNG(
      harnessStage(DesignSceneFixtures.harnessUnavailableModel()),
      size: size, name: "harness_state_unavailable.png", dir: dir)
  }

  private func harnessStage(_ model: HarnessStreamModel) -> some View {
    HarnessTabScreenView(model: model)
      .environment(\.chromeTranslucency, ChromeTranslucency())
      .environment(\.localization, LocalizationStore(language: .ja))
      .environment(\.chromeFontResolver, ChromeFontResolver())
  }
}
