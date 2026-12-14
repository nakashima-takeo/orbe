import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// `WindowController` における TopBar 設定歯車配線・モーダル保護・複数リポジトリ/休眠ハーネスタブ/
/// ボードからの対象リポジトリおよび WS 実効 `harness-default-agent` 解決・3 経路離脱フラッシュを守る。
///
/// 壊れると何が起きるか: TopBar 歯車で設定パレットが開かない、言語選択やオンボーディング等のモーダルを
/// 歯車クリックで上書きしてしまう、複数リポジトリ環境や休眠ハーネスタブで誤ったリポジトリ設定を編集する、
/// またはパレット閉鎖・別パレット切替・アプリ終了時にローカル指示の未フラッシュ下書きが消失する。
@MainActor
final class WindowControllerHarnessSettingsTests: OrbeTestCase {
  private func writeWorkspaces(_ file: WorkspacesFile) throws {
    try JSONEncoder().encode(file).write(to: workspacesFile())
  }

  private func seedDormantConversation(id: UUID, cwd: String, workspaceId: UUID) {
    let store = HarnessConversationStore.open(pruneOnOpen: false)
    defer { store.close() }
    let now = Date(timeIntervalSince1970: 1_760_000_000)
    let ok = store.syncConversation(
      .init(
        conversationId: id.uuidString,
        cwd: cwd,
        workspaceId: workspaceId,
        workspaceRootPath: cwd,
        title: "休眠会話",
        createdAt: now,
        updatedAt: now,
        clearClosure: false,
        sessions: [
          .init(
            id: "s1", seq: 1, kind: .claude, parentId: nil, role: nil, roleSource: nil,
            model: "fake-small", agentSessionId: "agent-s1", startSeq: 0,
            newEntries: [.message(text: "hi")])
        ]
      ))
    XCTAssertTrue(ok, "前提: 休眠会話シードの保存に成功する")
  }

  /// TopBar 歯車（`statusModel.onOpenSettings`）が `⌘,` と同一パレットを開き、既に開いていれば
  /// 再フォーカスのみ、モーダル表示中は上書きしない（対: 非モーダルオーバーレイからは差し替え可）。
  func testTopBarGearOpensSameSettingsPaletteAndRespectsModalOverlays() throws {
    let repo = try TempGitRepo(name: "wc-gear")
    try writeWorkspaces(
      WorkspacesFile(
        version: WorkspacePersistence.version, activeWorkspace: 0,
        workspaces: [
          WorkspaceState(
            name: "main", rootPath: repo.root, activeTab: 0,
            tabs: [.terminal(cwd: repo.root)])
        ]))
    AppStatePersistence.save(AppStateFile(preferredLanguage: "ja"))

    let wc = WindowController(window: OrbeWindowFake())
    defer { wc.finalizeHarnessForTermination() }

    wc.model.statusModel.onOpenSettings()
    XCTAssertEqual(wc.presentedOverlay, .settingsPalette)
    let opened = try XCTUnwrap(wc.model.settingsPalette)
    let tokenBefore = opened.render.focusToken

    wc.model.statusModel.onOpenSettings()
    XCTAssertTrue(wc.model.settingsPalette === opened, "既に開いているときは同一インスタンスを再フォーカスのみ")
    XCTAssertGreaterThan(opened.render.focusToken, tokenBefore)

    // 閉じた後に ⌘, 経由でも同一の設定パレット（ハーネス入口付き）が開く。
    wc.dismissPalette()
    XCTAssertTrue(wc.handleWindowKeyCommand(.showSettings))
    XCTAssertEqual(wc.presentedOverlay, .settingsPalette)
    XCTAssertNotNil(
      wc.model.settingsPalette?.rootRowIndex(for: .subpalette(.harnessInstructions)))

    // モーダル 3 種表示中は歯車・showSettingsPalette()・showUpdateCheck() ともに上書きしない。
    wc.dismissPalette()
    var updateChecks = 0
    wc.updateState.onCheckNow = { updateChecks += 1 }
    let modals: [AppShellModel.Overlay] = [.languageSelect, .onboarding, .updateChanges]
    for modal in modals {
      if modal == .updateChanges {
        wc.model.overlay = .none
        wc.showSettingsPalette()
        wc.model.settingsPalette?.openSubpalette(.harnessInstructions)
      }
      wc.model.overlay = modal
      wc.model.statusModel.onOpenSettings()
      XCTAssertEqual(wc.presentedOverlay, modal, "モーダル \(modal) は歯車で上書きしない")
      wc.showSettingsPalette()
      XCTAssertEqual(wc.presentedOverlay, modal, "モーダル \(modal) は showSettingsPalette で上書きしない")
      wc.showUpdateCheck()
      XCTAssertEqual(wc.presentedOverlay, modal, "モーダル \(modal) は showUpdateCheck で上書きしない")
      XCTAssertEqual(updateChecks, 0, "モーダル \(modal) 表示中は更新確認を走らせない")
      if modal == .updateChanges {
        XCTAssertEqual(
          wc.model.settingsPalette?.activeSubpalette?.id, .harnessInstructions,
          ".updateChanges 表示中の showUpdateCheck で背面設定パレットを書き換えない")
      }
    }

    // 対: 非モーダルの Attention パレット表示中は歯車から設定パレットへ差し替えられ、通常時は showUpdateCheck も動く。
    wc.model.overlay = .none
    wc.dismissPalette()
    wc.toggleAttentionPalette()
    XCTAssertEqual(wc.presentedOverlay, .attentionPalette)
    wc.model.statusModel.onOpenSettings()
    XCTAssertEqual(
      wc.presentedOverlay, .settingsPalette,
      "非モーダルオーバーレイからは歯車で設定パレットへ差し替えられる（モーダル保護の対）")
    wc.showUpdateCheck()
    XCTAssertEqual(wc.presentedOverlay, .settingsPalette)
    XCTAssertEqual(wc.model.settingsPalette?.render.breadcrumb, "‹ アップデート")
    XCTAssertEqual(updateChecks, 1, "非モーダル時は showUpdateCheck がアップデート面を開き確認を走らせる")
  }

  private struct MultiRepoFixture {
    let wc: WindowController
    let wsRootRepo: TempGitRepo
    let repoAlpha: TempGitRepo
    let repoBeta: TempGitRepo
    let plainDir: URL
  }

  private func makeMultiRepoFixture() throws -> MultiRepoFixture {
    let wsRootRepo = try TempGitRepo(name: "ws-root")
    let repoAlpha = try TempGitRepo(name: "repo-alpha")
    let repoBeta = try TempGitRepo(name: "repo-beta")
    let plainDir = TestScratch.caseDir.appendingPathComponent(
      "plain-folder-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: plainDir, withIntermediateDirectories: true)

    let homeId = UUID()
    let dormantId = UUID()
    seedDormantConversation(id: dormantId, cwd: repoBeta.root, workspaceId: homeId)

    var globalSettings = SettingsLayer()
    globalSettings[SettingKeys.harnessDefaultAgent] = HarnessAgentKind.claude.rawValue
    SettingsPersistence.saveGlobal(globalSettings)
    var wsOverride = SettingsLayer()
    wsOverride[SettingKeys.harnessDefaultAgent] = HarnessAgentKind.codex.rawValue

    try writeWorkspaces(
      WorkspacesFile(
        version: WorkspacePersistence.version, activeWorkspace: 0,
        workspaces: [
          WorkspaceState(
            name: "Home", rootPath: wsRootRepo.root, activeTab: 0,
            tabs: [
              .terminal(cwd: repoAlpha.root),
              .harness(cwd: wsRootRepo.root, conversationId: dormantId),
              .terminal(cwd: plainDir.path),
            ],
            settingsOverride: wsOverride, id: homeId),
          WorkspaceState(
            name: "empty-ws", rootPath: wsRootRepo.root, activeTab: 0, tabs: []),
        ],
        homeWorkspaceId: homeId))
    AppStatePersistence.save(AppStateFile(preferredLanguage: "ja"))
    return MultiRepoFixture(
      wc: WindowController(window: OrbeWindowFake()),
      wsRootRepo: wsRootRepo, repoAlpha: repoAlpha, repoBeta: repoBeta, plainDir: plainDir)
  }

  /// 端末タブ・休眠ハーネスタブ（DB 正本 `cwd` 優先）・ボード（`workspace.rootPath` フォールバック）・
  /// 非 git フォルダタブで対象リポジトリとヘッダピルおよび WS 実効 `harness-default-agent` を正しく解決する。
  func testShowSettingsPaletteResolvesTargetAcrossTabsAndEffectiveHarnessDefaultAgent() throws {
    let fx = try makeMultiRepoFixture()
    let wc = fx.wc
    defer { wc.finalizeHarnessForTermination() }

    // 1. 端末タブ（repo-alpha）: ヘッダピルは repo-alpha、合成プレビュー初期 CLI は WS 実効値 codex。
    wc.showSettingsPalette()
    let p1 = try XCTUnwrap(wc.model.settingsPalette)
    XCTAssertEqual(p1.values.scope, .global, "前提: パレット root は常に global スコープで開く")
    p1.openSubpalette(.harnessPromptPreview)
    let preview1 = try XCTUnwrap(p1.activeSubpalette as? HarnessPromptPreviewSubpaletteController)
    XCTAssertEqual(p1.render.headerPills.first?.label, fx.repoAlpha.dir.lastPathComponent)
    XCTAssertEqual(preview1.previewModel.activeAgent, .codex, "root スコープ非依存で WS 実効値を使う")
    wc.dismissPalette()

    // 2. 休眠ハーネスタブ（binding == .dormant・キャッシュ cwd は ws-root・DB 正本は repo-beta）:
    let dormantTab = wc.current.tabs[1]
    guard case .dormant = dormantTab.harnessBody?.binding else {
      return XCTFail("前提: 未選択ハーネスタブは休眠状態")
    }
    XCTAssertTrue(wc.store.recordSelection(.tab(dormantTab), inWorkspaceAt: 0))
    wc.showSettingsPalette()
    let p2 = try XCTUnwrap(wc.model.settingsPalette)
    p2.openSubpalette(.harnessInstructions)
    XCTAssertEqual(
      p2.render.headerPills.first?.label, fx.repoBeta.dir.lastPathComponent,
      "休眠ハーネスタブはキャッシュではなく DB 正本 cwd からリポジトリを解決")
    wc.dismissPalette()

    // 3. ボード選択（activeTab == nil）: Home の実効 workspace.rootPath へフォールバック。
    wc.select(.board)
    wc.showSettingsPalette()
    let p3 = try XCTUnwrap(wc.model.settingsPalette)
    p3.openSubpalette(.harnessInstructions)
    let expectedHomeName = URL(fileURLWithPath: wc.current.rootPath).lastPathComponent
    XCTAssertEqual(p3.render.headerPills.first?.label, expectedHomeName)
    wc.dismissPalette()

    // 4. 非 git フォルダの端末タブ: directory スコープ解決、ローカル指示は workspace 初期層、チーム共有は「このフォルダ」。
    wc.select(2)
    wc.showSettingsPalette()
    let p4 = try XCTUnwrap(wc.model.settingsPalette)
    p4.openSubpalette(.harnessInstructions)
    let inst4 = try XCTUnwrap(p4.activeSubpalette as? HarnessInstructionsSubpaletteController)
    XCTAssertEqual(p4.render.headerPills.first?.label, fx.plainDir.lastPathComponent)
    XCTAssertEqual(inst4.editor.activeLayer, .workspace)
    p4.openSubpalette(.harnessSharedRules)
    XCTAssertEqual(p4.render.segments[1].label, "このフォルダ")
    wc.dismissPalette()

    // 5. タブ 0 枚の空 workspace: workspace.rootPath の git リポジトリへフォールバックし、global 既定 claude を採用。
    wc.select(.empty, inWorkspaceAt: 1)
    wc.showSettingsPalette()
    let p5 = try XCTUnwrap(wc.model.settingsPalette)
    p5.openSubpalette(.harnessPromptPreview)
    let preview5 = try XCTUnwrap(p5.activeSubpalette as? HarnessPromptPreviewSubpaletteController)
    XCTAssertEqual(p5.render.headerPills.first?.label, fx.wsRootRepo.dir.lastPathComponent)
    XCTAssertEqual(preview5.previewModel.activeAgent, .claude)
  }

  /// 外部離脱（`dismissPalette`）・別オーバーレイ差し替え（`overlayDidChange`）・アプリ終了経路
  /// （`settleSettingsPaletteEditing` → `finalizeHarnessForTermination`）の 3 経路すべてで、
  /// デバウンス中のローカル指示下書きが SQLite DB に同期永続化される。
  func testExternalDismissOverlaySwapAndTerminationFlushLocalInstructions() throws {
    let repo = try TempGitRepo(name: "wc-flush")
    try writeWorkspaces(
      WorkspacesFile(
        version: WorkspacePersistence.version, activeWorkspace: 0,
        workspaces: [
          WorkspaceState(
            name: "main", rootPath: repo.root, activeTab: 0,
            tabs: [.terminal(cwd: repo.root)])
        ]))
    AppStatePersistence.save(AppStateFile(preferredLanguage: "ja"))

    let target = try XCTUnwrap(HarnessRepositoryTarget.resolve(path: repo.root))
    let commonDir = try XCTUnwrap(target.gitCommonDir)

    let wc = WindowController(window: OrbeWindowFake())
    var finalized = false
    defer { if !finalized { wc.finalizeHarnessForTermination() } }

    // 経路 1: 外部 dismissPalette() → overlayDidChange() で同期保存。
    wc.showSettingsPalette()
    let p1 = try XCTUnwrap(wc.model.settingsPalette)
    p1.openSubpalette(.harnessInstructions)
    let ctrl1 = try XCTUnwrap(p1.activeSubpalette as? HarnessInstructionsSubpaletteController)
    ctrl1.editor.currentDraft = "経路1-外部閉鎖"
    XCTAssertNil(
      wc.harnessRuntime.configStore.instruction(scope: .repository(commonDir)),
      "前提: 300ms デバウンス発火前は未保存")
    wc.dismissPalette()
    XCTAssertEqual(
      wc.harnessRuntime.configStore.instruction(scope: .repository(commonDir)), "経路1-外部閉鎖")

    // 経路 2: 別オーバーレイ差し替え（Attention パレット）→ overlayDidChange() で同期保存。
    wc.showSettingsPalette()
    let p2 = try XCTUnwrap(wc.model.settingsPalette)
    p2.openSubpalette(.harnessInstructions)
    let ctrl2 = try XCTUnwrap(p2.activeSubpalette as? HarnessInstructionsSubpaletteController)
    ctrl2.editor.currentDraft = "経路2-別オーバーレイ差し替え"
    wc.toggleAttentionPalette()
    XCTAssertEqual(wc.presentedOverlay, .attentionPalette)
    XCTAssertEqual(
      wc.harnessRuntime.configStore.instruction(scope: .repository(commonDir)),
      "経路2-別オーバーレイ差し替え")

    // 経路 3: アプリ終了（settleSettingsPaletteEditing → finalizeHarnessForTermination）後に
    // ディスク SQLite を再オープンして永続化を検証。
    wc.showSettingsPalette()
    let p3 = try XCTUnwrap(wc.model.settingsPalette)
    p3.openSubpalette(.harnessInstructions)
    let ctrl3 = try XCTUnwrap(p3.activeSubpalette as? HarnessInstructionsSubpaletteController)
    ctrl3.editor.currentDraft = "経路3-アプリ終了前フラッシュ"
    wc.settleSettingsPaletteEditing()
    wc.finalizeHarnessForTermination()
    finalized = true

    let reopened = HarnessConfigStore.open()
    defer { reopened.close() }
    XCTAssertEqual(
      reopened.instruction(scope: .repository(commonDir)), "経路3-アプリ終了前フラッシュ",
      "終了前フラッシュが DB クローズ前にディスクへ永続化される")
  }
}
