import SwiftUI
import XCTest

@testable import Orbe

extension DesignGallerySnapshotTests {
  private var updateStage: NSSize { NSSize(width: 640, height: 520) }

  func renderUpdateSnapshots(dir: URL) throws {
    try renderUpdateToastAndChanges(dir: dir)
    try renderUpdateSettingsSnapshots(dir: dir)
  }

  private func renderUpdateToastAndChanges(dir: URL) throws {
    let stage = updateStage
    let l10n = LocalizationStore(language: .ja)

    try writePNG(
      ZStack(alignment: .bottomTrailing) {
        BackgroundGlow()
        UpdateToastView(state: DesignSceneFixtures.updateReadyState())
          .padding(Theme.Space.bar)
      }
      .frame(width: stage.width, height: stage.height)
      .environment(\.localization, l10n),
      size: stage, name: "update_toast.png", dir: dir)

    let noteCases: [(String, String)] = [
      ("update_changes.png", DesignSceneFixtures.updateSampleNotes),
      ("update_changes_long.png", DesignSceneFixtures.updateLongSampleNotes),
      ("update_changes_fix_only.png", DesignSceneFixtures.updateFixOnlyNotes),
      ("update_changes_neutral.png", DesignSceneFixtures.updateNeutralNotes),
      ("update_changes_nested.png", DesignSceneFixtures.updateNestedSampleNotes),
      ("update_changes_nested_deep.png", DesignSceneFixtures.updateNestedDeepNotes),
      ("update_changes_markdown_blocks.png", DesignSceneFixtures.updateMarkdownBlocksNotes),
      ("update_changes_markdown_table.png", DesignSceneFixtures.updateMarkdownTableNotes),
    ]
    for (name, notes) in noteCases {
      try writePNG(
        ZStack {
          BackgroundGlow()
          UpdateChangesOverlay(model: DesignSceneFixtures.updateReadyState(notes: notes))
        }
        .frame(width: stage.width, height: stage.height)
        .environment(\.localization, l10n),
        size: stage, name: name, dir: dir)
    }
  }

  private func renderUpdateSettingsSnapshots(dir: URL) throws {
    let l10n = LocalizationStore(language: .ja)
    let cases: [(String, SettingsPaletteModel)] = [
      ("ready", DesignSceneFixtures.updateSettingsModel(DesignSceneFixtures.updateReadyState())),
      (
        "checking",
        DesignSceneFixtures.updateSettingsModel(DesignSceneFixtures.updateCheckingState())
      ),
      (
        "downloading",
        DesignSceneFixtures.updateSettingsModel(DesignSceneFixtures.updateDownloadingState())
      ),
      (
        "uptodate",
        DesignSceneFixtures.updateSettingsModel(DesignSceneFixtures.updateUpToDateState())
      ),
      ("failed", DesignSceneFixtures.updateSettingsModel(DesignSceneFixtures.updateFailedState())),
      (
        "ready_busy",
        DesignSceneFixtures.updateSettingsModel(
          DesignSceneFixtures.updateReadyBusyState(), selectCheckNow: true)
      ),
      (
        "background_checking",
        DesignSceneFixtures.updateSettingsModel(DesignSceneFixtures.updateBackgroundCheckingState())
      ),
      (
        "unavailable",
        DesignSceneFixtures.updateSettingsModel(DesignSceneFixtures.updateUnavailableState())
      ),
      (
        "never_checked",
        DesignSceneFixtures.updateSettingsModel(DesignSceneFixtures.updateNeverCheckedState())
      ),
    ]
    let stage = NSSize(width: 500, height: 520)
    for (name, model) in cases {
      try writePNG(
        paletteSnapshot(model.render, canvas: stage).environment(\.localization, l10n),
        size: stage, name: "update_settings_\(name).png", dir: dir)
    }
  }
}
