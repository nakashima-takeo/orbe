import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 実 `WindowController.showSettingsPalette()` における `HarnessModelCatalog.resolveOptions`
/// （ライブ優先・キャッシュ補完）と既定モデル設定保存の結線を守る。
///
/// 壊れると何が起きるか: 設定パレットの「ハーネスの既定モデル」や「役割」モデル選択面が
/// 稼働中ライブハブの最新候補を見ずに古いキャッシュや空一覧しか出せず、確定した既定モデルも
/// `settingsStore` へ保存されない。
extension WindowControllerHarnessSettingsTests {
  /// 実 `WindowController` でライブハーネスハブ稼働中に `showSettingsPalette()` を開くと、
  /// キャッシュよりライブ候補が優先されて既定モデル 2 段目および役割モデル選択面の双方へ配線され、
  /// 既定モデル確定が `settingsStore` へ保存されることを検証する。
  func testShowSettingsPaletteWiresLiveModelsIntoDefaultModelsAndRolePicker() throws {
    let repo = try TempGitRepo(name: "wc-default-model-palette")
    try seedReviewerRoleAndWorkspaces(repo: repo)

    let wc = WindowController(window: OrbeWindowFake())
    defer {
      HarnessEngineTestSupport.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }

    // ライブハブ（fake-small / fake-large）を起動した後に別値のキャッシュを積み、ライブ優先を観察可能にする。
    _ = try HarnessEngineTestSupport.awaitMain {
      try await wc.harnessHubRegistry.openNew(
        HarnessEngineTestSupport.makeOptions(
          cwd: repo.root, workspaceId: wc.current.id, workspaceRootPath: repo.root,
          kind: .claude, store: wc.harnessConversationStore))
    }
    wc.harnessHubRegistry.commitModelCache(
      kind: .claude,
      choice: HarnessModelChoice(
        configId: "model", currentValue: "stale-cached-model",
        options: [HarnessACPSelectOption(value: "stale-cached-model", name: "Stale Cached")]),
      origin: .acp)

    wc.showSettingsPalette()
    let palette = try XCTUnwrap(wc.model.settingsPalette)

    // 1. 既定モデル 2 段目: キャッシュではなくライブ候補が配線され、確定で settingsStore へ保存される。
    palette.drillIntoHarnessDefaultModels()
    palette.render.selected = 0  // claude
    palette.render.onActivate()
    XCTAssertTrue(
      palette.harnessDefaultModelPickerRows.contains(.option("fake-large")),
      "既定モデル 2 段目へライブ候補が配線される")
    XCTAssertFalse(
      palette.harnessDefaultModelPickerRows.contains(.option("stale-cached-model")),
      "ライブ候補があるときはキャッシュより優先される")
    palette.render.selected = try XCTUnwrap(
      palette.harnessDefaultModelPickerRows.firstIndex(of: .option("fake-large")))
    palette.render.onActivate()
    XCTAssertEqual(
      wc.settingsStore.global[SettingKeys.harnessDefaultModelClaude], "fake-large",
      "既定モデル 2 段目の確定が settingsStore へ保存される")

    // 2. 役割モデル選択面でも同じ resolveModelOptions seam 経由でライブ候補が優先される。
    try assertRolePickerPrefersLiveOverCache(palette: palette)
  }

  private func seedReviewerRoleAndWorkspaces(repo: TempGitRepo) throws {
    try FileManager.default.createDirectory(
      at: repo.dir.appendingPathComponent(".orbe/roles", isDirectory: true),
      withIntermediateDirectories: true)
    try Data("---\ndescription: role\n---\nbody\n".utf8)
      .write(to: repo.dir.appendingPathComponent(".orbe/roles/reviewer.md"))
    try JSONEncoder().encode(
      WorkspacesFile(
        version: WorkspacePersistence.version, activeWorkspace: 0,
        workspaces: [
          WorkspaceState(
            name: "main", rootPath: repo.root, activeTab: 0, tabs: [.terminal(cwd: repo.root)])
        ])
    ).write(to: workspacesFile())
    AppStatePersistence.save(
      AppStateFile(cachedShellPath: "/usr/bin:/bin", preferredLanguage: "ja"))
  }

  private func assertRolePickerPrefersLiveOverCache(palette: SettingsPaletteModel) throws {
    palette.render.onLeft()  // 1 段目 → root
    palette.openSubpalette(.harnessRoles)
    palette.render.onTapSegment(1)
    let roleCtrl = try XCTUnwrap(palette.activeSubpalette as? HarnessRolesSubpaletteController)
    palette.render.selected = try XCTUnwrap(
      roleCtrl.assignmentListRows.firstIndex(of: .roleName("reviewer")))
    palette.render.onActivate()
    palette.render.selected = try XCTUnwrap(
      roleCtrl.assignmentEditRows.firstIndex(of: .cli(.claude)))
    palette.render.onActivate()
    palette.render.selected = try XCTUnwrap(roleCtrl.assignmentEditRows.firstIndex(of: .model))
    palette.render.onActivate()
    XCTAssertTrue(
      roleCtrl.modelPickerRows.contains(.option("fake-large")),
      "役割モデル選択面にもライブ候補が優先配線される")
    XCTAssertFalse(roleCtrl.modelPickerRows.contains(.option("stale-cached-model")))
  }
}
