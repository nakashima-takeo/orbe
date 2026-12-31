import AppKit
import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class HarnessComposerAndInterruptTests: OrbeTestCase {
  typealias Support = HarnessEngineTestSupport

  override func setUpWithError() throws {
    try super.setUpWithError()
    AppStatePersistence.save(
      AppStateFile(cachedShellPath: "/usr/bin:/bin", preferredLanguage: "ja"))
  }

  func testCwdScopedInputHistoryRequiresFirstVisualLineStashesDraftAndResetsOnEditOrCwdChange()
    throws
  {
    let store = HarnessConversationStore.open()
    defer { store.close() }
    let cwdA = TestScratch.caseDir.appendingPathComponent("repo-a").path
    let cwdB = TestScratch.caseDir.appendingPathComponent("repo-b").path
    store.appendInputHistory(cwd: cwdA, text: "older-a")
    store.appendInputHistory(cwd: cwdA, text: "newer-a")
    store.appendInputHistory(cwd: cwdB, text: "only-b")

    let actions = HarnessStreamActions(loadInputHistory: { cwd in
      (try? store.loadInputHistory(cwd: cwd, limit: nil).map(\.text)) ?? []
    })
    let stream = HarnessStreamModel.preview(
      screenMode: .stream(banner: nil), cwd: cwdA, actions: actions)
    stream.configurePreviewInteraction(isLive: true)
    let composer = stream.composer
    composer.updateDraftFromUser("editing-now")

    XCTAssertFalse(
      composer.handleMoveCommand(.moveUp, hasSelection: false, isAtFirstVisualLine: false))
    XCTAssertFalse(
      composer.handleMoveCommand(.moveUp, hasSelection: true, isAtFirstVisualLine: true))
    XCTAssertEqual(composer.draft, "editing-now")

    XCTAssertTrue(
      composer.handleMoveCommand(.moveUp, hasSelection: false, isAtFirstVisualLine: true))
    XCTAssertEqual(composer.draft, "newer-a")
    XCTAssertTrue(composer.programmaticDiscardUndo, "履歴復元は Undo 履歴を破棄する")

    XCTAssertTrue(
      composer.handleMoveCommand(.moveUp, hasSelection: false, isAtFirstVisualLine: false))
    XCTAssertEqual(composer.draft, "older-a")
    XCTAssertTrue(
      composer.handleMoveCommand(.moveUp, hasSelection: false, isAtFirstVisualLine: true))
    XCTAssertEqual(composer.draft, "older-a", "最古履歴でクランプする")

    XCTAssertTrue(
      composer.handleMoveCommand(.moveDown, hasSelection: false, isAtFirstVisualLine: true))
    XCTAssertEqual(composer.draft, "newer-a")
    XCTAssertTrue(
      composer.handleMoveCommand(.moveDown, hasSelection: false, isAtFirstVisualLine: true))
    XCTAssertEqual(composer.draft, "editing-now", "0 より先の ↓ で編集中下書きを復元する")
    XCTAssertFalse(
      composer.handleMoveCommand(.moveDown, hasSelection: false, isAtFirstVisualLine: true))

    XCTAssertTrue(
      composer.handleMoveCommand(.moveUp, hasSelection: false, isAtFirstVisualLine: true))
    composer.updateDraftFromUser("newer-a!")
    XCTAssertNil(composer.historyIndex)
    XCTAssertFalse(
      composer.handleMoveCommand(.moveDown, hasSelection: false, isAtFirstVisualLine: true))

    store.appendInputHistory(cwd: cwdA, text: "from-other-tab")
    XCTAssertTrue(
      composer.handleMoveCommand(.moveUp, hasSelection: false, isAtFirstVisualLine: true))
    XCTAssertEqual(composer.draft, "from-other-tab", "履歴開始時に最新 DB 履歴を再読込する")

    composer.sync(cwd: cwdB, canCompose: true, escapeOperation: nil, acceptsModelCommand: true)
    XCTAssertTrue(
      composer.handleMoveCommand(.moveUp, hasSelection: false, isAtFirstVisualLine: true))
    XCTAssertEqual(composer.draft, "only-b")
  }

  func testSlashCompletionFiltersTrustedSkillsSplitsTriggersKeepsEscDismissAndGuardsGeneration()
    throws
  {
    let env = try seedRealCatalogForSlashTest()
    defer { env.store.close() }

    var modelPaletteOpened = 0
    let actions = HarnessStreamActions(
      onOpenModelPalette: { modelPaletteOpened += 1 },
      loadTrustedSkills: { cwd in
        let snapshot = env.store.snapshot()
        return await Task.detached(priority: .userInitiated) {
          HarnessExtensionCatalogLoader.loadRuntime(
            userRoot: env.userRoot, repositoryPath: cwd,
            policyForTarget: { snapshot.extensionCatalogPolicy(target: $0, workspaceId: nil) }
          ).runtime.skills
        }.value
      }
    )
    let stream = HarnessStreamModel.preview(
      screenMode: .stream(banner: nil), cwd: env.repoRoot.path, actions: actions)
    stream.configurePreviewInteraction(isLive: true)
    stream.focusCoordinator.setSimulatedFocus(.composer)
    let composer = stream.composer

    composer.updateDraftFromUser("/")
    XCTAssertEqual(composer.slashCandidates.first?.name, "model")
    XCTAssertEqual(composer.slashCandidates.first?.kind, .command)

    pumpMain(
      until: { composer.slashCandidates.count == 4 }, timeout: Support.timeout,
      "信頼済みスキル 3 件＋/model が揃う")
    composer.sync(
      cwd: env.repoRoot.path, canCompose: true, escapeOperation: nil, acceptsModelCommand: false)
    XCTAssertEqual(
      Set(composer.slashCandidates.map(\.name)), ["shared", "repo-trusted", "user-only"],
      "確認待ち中は /model を除外しつつ信頼済みスキル候補を維持する")
    composer.sync(
      cwd: env.repoRoot.path, canCompose: true, escapeOperation: nil, acceptsModelCommand: true)
    XCTAssertEqual(composer.slashCandidates.first?.name, "model", "確認待ち解除で /model が先頭へ復帰する")
    let byName = Dictionary(uniqueKeysWithValues: composer.slashCandidates.map { ($0.name, $0) })
    XCTAssertEqual(byName["shared"]?.kind, .skill(source: .repository, overridesUser: true))
    XCTAssertEqual(byName["repo-trusted"]?.kind, .skill(source: .repository, overridesUser: false))
    XCTAssertEqual(byName["user-only"]?.kind, .skill(source: .user, overridesUser: false))
    let expectedUserDesc =
      "line1 " + String(repeating: "d", count: HarnessTextSanitizer.defaultTitleLimit - 6)
    XCTAssertEqual(
      byName["user-only"]?.description, expectedUserDesc,
      "実 SKILL.md の複数行・200 スカラ超の description が単一行化・200 スカラへ切り詰められる")
    XCTAssertNil(byName["Invalid Name"], "不正スキルは `/` 補完に出さない")

    verifySlashFilteringTriggersAndEscDismiss(
      composer: composer, cwd: env.repoRoot.path, modelPaletteOpened: { modelPaletteOpened })
    verifySlashAsyncGenerationGuard()
  }

  struct LiveStreamFixture {
    let hub: HarnessHub
    let body: HarnessTabBody
    let stream: HarnessStreamModel
  }

  func makeLiveStream(
    provider: HarnessContextProvider = TrustingContextProvider(),
    actions: HarnessStreamActions,
    kind: HarnessAgentKind = .claude,
    launcher: HarnessAdapterLauncher? = nil
  ) throws -> LiveStreamFixture {
    let hub = try Support.awaitMain {
      try await HarnessHub.start(
        Support.makeOptions(kind: kind, launcher: launcher, contextProvider: provider))
    }
    let body = HarnessTabBody(
      conversationId: try XCTUnwrap(UUID(uuidString: hub.conversationId)),
      cwd: hub.cwd, binding: .fresh())
    let stream = HarnessStreamModel(body: body, actions: actions)
    body.onChange = { [weak stream] change in
      MainActor.assumeIsolated { stream?.handleBodyChange(change) }
    }
    body.attachHub(hub)
    return LiveStreamFixture(hub: hub, body: body, stream: stream)
  }
}

extension HarnessComposerAndInterruptTests {
  private struct CatalogFixture {
    let userRoot: URL
    let repoRoot: URL
    let store: HarnessConfigStore
  }

  private func seedRealCatalogForSlashTest() throws -> CatalogFixture {
    let base = TestScratch.caseDir.appendingPathComponent("slash-catalog", isDirectory: true)
    let userRoot = base.appendingPathComponent("home", isDirectory: true)
    let repoRoot = base.appendingPathComponent("repo", isDirectory: true)

    let longMultiDesc = "|\n  line1\n  " + String(repeating: "d", count: 220)
    try writeSkill(
      at: userRoot.appendingPathComponent("skills/user-only/SKILL.md"), name: "user-only",
      desc: longMultiDesc)
    try writeSkill(
      at: userRoot.appendingPathComponent("skills/shared/SKILL.md"), name: "shared",
      desc: "u-shared")
    try writeSkill(
      at: repoRoot.appendingPathComponent(".orbe/skills/shared/SKILL.md"), name: "shared",
      desc: "r-shared")
    try writeSkill(
      at: repoRoot.appendingPathComponent(".orbe/skills/repo-trusted/SKILL.md"),
      name: "repo-trusted", desc: "trusted")
    try writeSkill(
      at: repoRoot.appendingPathComponent(".orbe/skills/Invalid Name/SKILL.md"),
      name: "Invalid Name", desc: "invalid")

    let store = HarnessConfigStore.open()
    let target = try XCTUnwrap(HarnessRepositoryTarget.resolve(path: repoRoot.path))
    try store.setRepositoryTrust(scope: target.scope)
    return CatalogFixture(userRoot: userRoot, repoRoot: repoRoot, store: store)
  }

  private func writeSkill(at url: URL, name: String, desc: String) throws {
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    let body = "---\nname: \(name)\ndescription: \(desc)\n---\nbody for \(desc)\n"
    try Data(body.utf8).write(to: url)
  }

  private func verifySlashFilteringTriggersAndEscDismiss(
    composer: HarnessComposerModel,
    cwd: String,
    modelPaletteOpened: () -> Int
  ) {
    composer.updateDraftFromUser("/S")
    XCTAssertEqual(
      composer.slashCandidates.map(\.name), ["shared", "repo-trusted", "user-only"],
      "大文字 /S でも先頭一致 shared を部分一致 repo-trusted / user-only より先頭に並べる")
    XCTAssertEqual(composer.slashSelectedIndex, 0)

    XCTAssertTrue(
      composer.handleMoveCommand(.moveDown, hasSelection: false, isAtFirstVisualLine: true))
    XCTAssertEqual(composer.slashSelectedIndex, 1)
    XCTAssertTrue(
      composer.handleMoveCommand(.moveDown, hasSelection: false, isAtFirstVisualLine: true))
    XCTAssertEqual(composer.slashSelectedIndex, 2)
    XCTAssertTrue(
      composer.handleMoveCommand(.moveDown, hasSelection: false, isAtFirstVisualLine: true))
    XCTAssertEqual(composer.slashSelectedIndex, 0, "末尾から先頭へ循環する")
    XCTAssertTrue(
      composer.handleMoveCommand(.moveUp, hasSelection: false, isAtFirstVisualLine: true))
    XCTAssertEqual(composer.slashSelectedIndex, 2, "先頭から末尾へ循環する")
    composer.completeSlashSelection(at: nil, via: .enter)
    XCTAssertEqual(composer.draft, "/user-only ", "at: nil は現在選択中の非 0 候補を確定する")

    composer.updateDraftFromUser("/")
    pumpMain(until: { composer.slashCandidates.count == 4 }, timeout: Support.timeout)
    XCTAssertEqual(composer.slashCandidates.first?.name, "model")
    XCTAssertEqual(composer.slashSelectedIndex, 0)
    composer.updateDraftFromUser("/r")
    XCTAssertEqual(
      composer.slashCandidates.first?.name, "repo-trusted", "先頭一致候補が最上位に並ぶ")
    XCTAssertEqual(composer.slashSelectedIndex, 0, "クエリ変化時は先頭 0 へリセットする")

    composer.updateDraftFromUser("/zzz-no-match")
    XCTAssertFalse(composer.isSlashPopupOpen)

    composer.updateDraftFromUser("/mo")
    XCTAssertTrue(composer.isSlashPopupOpen)
    composer.dismissSlashPopup()
    XCTAssertFalse(composer.isSlashPopupOpen)
    composer.sync(cwd: cwd, canCompose: true, escapeOperation: nil, acceptsModelCommand: true)
    XCTAssertFalse(composer.isSlashPopupOpen, "Esc で閉じた同一トークンは再表示しない")
    composer.updateDraftFromUser("/mod")
    XCTAssertTrue(composer.isSlashPopupOpen, "トークン変更で補完が再活性化する")

    composer.setComposing(true)
    XCTAssertFalse(composer.isSlashPopupOpen, "IME 変換中は `/` 補完を表示しない")
    composer.setComposing(false)
    XCTAssertTrue(composer.isSlashPopupOpen)

    composer.completeSlashSelection(at: 0, via: .tab)
    XCTAssertEqual(composer.draft, "/model ")
    XCTAssertEqual(modelPaletteOpened(), 0)

    composer.updateDraftFromUser("/mo")
    composer.completeSlashSelection(at: 0, via: .enter)
    XCTAssertEqual(composer.draft, "")
    XCTAssertEqual(modelPaletteOpened(), 1)

    composer.updateDraftFromUser("/mo")
    composer.completeSlashSelection(at: 0, via: .click)
    XCTAssertEqual(composer.draft, "")
    XCTAssertEqual(modelPaletteOpened(), 2)

    for trigger in [HarnessComposerModel.SlashTrigger.tab, .enter, .click] {
      composer.updateDraftFromUser("/sh")
      pumpMain(until: { composer.slashCandidates.first?.name == "shared" })
      composer.completeSlashSelection(at: 0, via: trigger)
      XCTAssertEqual(composer.draft, "/shared ", "スキルは全確定経路で '/<name> ' 展開")
    }
  }

  private func verifySlashAsyncGenerationGuard() {
    let firstGate = AsyncGate()
    let secondGate = AsyncGate()
    defer {
      firstGate.release()
      secondGate.release()
    }
    var callCount = 0
    var firstReturned = false
    let staleSkill = HarnessExtensionRuntimeSkill(
      name: .init(plugin: nil, localName: "stale-old"), source: .user,
      directoryPath: "/old", description: "stale",
      body: "", overridesUser: false)
    let freshSkill = HarnessExtensionRuntimeSkill(
      name: .init(plugin: nil, localName: "fresh-new"), source: .user,
      directoryPath: "/new", description: "\u{1B}[31mfresh\u{202E}\nline2\u{E0041}\u{1B}[0m",
      body: "", overridesUser: false)

    let actions = HarnessStreamActions(loadTrustedSkills: { _ in
      callCount += 1
      let idx = callCount
      if idx == 1 {
        _ = await firstGate.wait(resumeOnCancel: false)
        firstReturned = true
        return [staleSkill]
      }
      _ = await secondGate.wait(resumeOnCancel: false)
      return [freshSkill]
    })
    let stream = HarnessStreamModel.preview(
      screenMode: .stream(banner: nil), cwd: "/repo", actions: actions)
    stream.configurePreviewInteraction(isLive: true)
    stream.focusCoordinator.setSimulatedFocus(.composer)
    let composer = stream.composer

    composer.updateDraftFromUser("/")
    pumpMain(until: { callCount == 1 }, "1 回目の非同期ロード開始")
    composer.updateDraftFromUser("plain")
    composer.updateDraftFromUser("/")
    pumpMain(until: { callCount == 2 }, "2 回目の非同期ロード開始")

    secondGate.release()
    pumpMain(
      until: { composer.slashCandidates.contains { $0.name == "fresh-new" } },
      "新世代スキルが反映される")
    firstGate.release()
    pumpMain(until: { firstReturned }, "遅着した旧世代ロードが完了する")
    nextTurn()
    XCTAssertEqual(
      composer.slashCandidates.first { $0.name == "fresh-new" }?.description, "fresh line2",
      "注入スキルの説明文も ANSI・Bidi・Tag・改行を無害化して単一行にする")
    XCTAssertFalse(
      composer.slashCandidates.contains { $0.name == "stale-old" },
      "遅着した旧世代ロード結果が新世代候補を上書きしない")
  }
}
