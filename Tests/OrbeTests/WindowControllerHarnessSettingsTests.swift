import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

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

    wc.dismissPalette()
    XCTAssertTrue(wc.handleWindowKeyCommand(.showSettings))
    XCTAssertEqual(wc.presentedOverlay, .settingsPalette)
    XCTAssertNotNil(
      wc.model.settingsPalette?.rootRowIndex(for: .subpalette(.harnessInstructions)))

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
            id: homeId),
          WorkspaceState(
            name: "empty-ws", rootPath: wsRootRepo.root, activeTab: 0, tabs: []),
        ],
        homeWorkspaceId: homeId))
    AppStatePersistence.save(AppStateFile(preferredLanguage: "ja"))
    let wc = WindowController(window: OrbeWindowFake())
    try wc.harnessConfigStore.setGlobalFallbackPriority(
      [HarnessFallbackCandidate(kind: .claude, model: "claude-opus-4-6")], scope: .global)
    try wc.harnessConfigStore.setGlobalFallbackPriority(
      [HarnessFallbackCandidate(kind: .codex, model: "gpt-5.4")], scope: .workspace(homeId))
    return MultiRepoFixture(
      wc: wc,
      wsRootRepo: wsRootRepo, repoAlpha: repoAlpha, repoBeta: repoBeta, plainDir: plainDir)
  }

  func testShowSettingsPaletteResolvesTargetAcrossTabsAndWorkspaceFallbackPriority() throws {
    let fx = try makeMultiRepoFixture()
    let wc = fx.wc
    defer { wc.finalizeHarnessForTermination() }

    wc.showSettingsPalette()
    let p1 = try XCTUnwrap(wc.model.settingsPalette)
    XCTAssertEqual(p1.values.scope, .global, "前提: パレット root は常に global スコープで開く")
    p1.openSubpalette(.harnessPromptPreview)
    let preview1 = try XCTUnwrap(p1.activeSubpalette as? HarnessPromptPreviewSubpaletteController)
    XCTAssertEqual(p1.render.headerPills.first?.label, fx.repoAlpha.dir.lastPathComponent)
    XCTAssertEqual(preview1.previewModel.activeAgent, .codex, "root スコープ非依存で WS の実効の優先順を使う")
    wc.dismissPalette()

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

    wc.select(2)
    wc.showSettingsPalette()
    let p3 = try XCTUnwrap(wc.model.settingsPalette)
    p3.openSubpalette(.harnessInstructions)
    let inst3 = try XCTUnwrap(p3.activeSubpalette as? HarnessInstructionsSubpaletteController)
    XCTAssertEqual(p3.render.headerPills.first?.label, fx.plainDir.lastPathComponent)
    XCTAssertEqual(inst3.editor.activeLayer, .workspace)
    p3.openSubpalette(.harnessSharedRules)
    XCTAssertEqual(p3.render.segments[1].label, "このフォルダ")
    wc.dismissPalette()

    wc.select(.empty, inWorkspaceAt: 1)
    wc.showSettingsPalette()
    let p4 = try XCTUnwrap(wc.model.settingsPalette)
    p4.openSubpalette(.harnessPromptPreview)
    let preview4 = try XCTUnwrap(p4.activeSubpalette as? HarnessPromptPreviewSubpaletteController)
    XCTAssertEqual(p4.render.headerPills.first?.label, fx.wsRootRepo.dir.lastPathComponent)
    XCTAssertEqual(preview4.previewModel.activeAgent, .claude)
  }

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
