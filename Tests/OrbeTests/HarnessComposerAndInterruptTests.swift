import AppKit
import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 入力欄（`HarnessComposerModel` と `HarnessStreamModel+Interaction`）の `cwd` 別入力履歴、
/// `/` スラッシュ補完（`/model` 同期即表示・実カタログ信頼フィルタ・確定分離・`Esc` 再非表示・
/// 世代逆転防止・引数なし `/model` パレット一本化）、および会話中断（`Esc` 2 回連打タイムアウト・
/// 確認待ち最小入力欄の `Esc` 無動作・非選択 `⌃C`・未配信 `shown` の空欄限定自動復元）を守る。
///
/// 壊れると何が起きるか。複数行編集中に `↑` で下書きが消え、別リポジトリの履歴が混ざる。
/// 未信頼リポジトリスキルが `/` 補完へ漏れるか遅着ロードで候補が先祖返りする。
/// テキスト選択中や確認待ち最小入力欄の `Esc` で会話が誤中断され、中断時に未配信入力が消失または上書きされる。
@MainActor
final class HarnessComposerAndInterruptTests: OrbeTestCase {
  typealias Support = HarnessEngineTestSupport

  override func setUpWithError() throws {
    try super.setUpWithError()
    AppStatePersistence.save(
      AppStateFile(cachedShellPath: "/usr/bin:/bin", preferredLanguage: "ja"))
  }

  /// `cwd` 別入力履歴は先頭視覚行端かつ非選択でのみ起動し、編集中下書きの退避／復元・
  /// 1 文字編集での履歴モード解除・`cwd` 切替リセットが実 DB と一貫して動作する。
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

    // 先頭視覚行でない、またはテキスト選択ありでは履歴ブラウズへ入らない。
    XCTAssertFalse(
      composer.handleMoveCommand(.moveUp, hasSelection: false, isAtFirstVisualLine: false))
    XCTAssertFalse(
      composer.handleMoveCommand(.moveUp, hasSelection: true, isAtFirstVisualLine: true))
    XCTAssertEqual(composer.draft, "editing-now")

    // 先頭視覚行・非選択の ↑ で最新 → 最古（クランプ）→ ↓ で退避下書き復元。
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

    // 履歴ブラウズ中に 1 文字編集すると履歴モード解除。
    XCTAssertTrue(
      composer.handleMoveCommand(.moveUp, hasSelection: false, isAtFirstVisualLine: true))
    composer.updateDraftFromUser("newer-a!")
    XCTAssertNil(composer.historyIndex)
    XCTAssertFalse(
      composer.handleMoveCommand(.moveDown, hasSelection: false, isAtFirstVisualLine: true))

    // 別タブ送信で DB に追加された同一 cwd の最新履歴が次回の履歴ブラウズ開始時に即反映される。
    store.appendInputHistory(cwd: cwdA, text: "from-other-tab")
    XCTAssertTrue(
      composer.handleMoveCommand(.moveUp, hasSelection: false, isAtFirstVisualLine: true))
    XCTAssertEqual(composer.draft, "from-other-tab", "履歴開始時に最新 DB 履歴を再読込する")

    // cwd 切替で別リポジトリの履歴のみが読まれる。
    composer.sync(cwd: cwdB, canCompose: true, canInterrupt: false, hasInquiries: false)
    XCTAssertTrue(
      composer.handleMoveCommand(.moveUp, hasSelection: false, isAtFirstVisualLine: true))
    XCTAssertEqual(composer.draft, "only-b")
  }

  /// `/` 補完は `/model` を同期即表示し、実 `HarnessCatalogLoader.loadRuntime` 経由で
  /// 信頼済み有効スキル（層・上書き印付き）のみを載せて未信頼・不正スキルを除外する。
  /// `/model` とスキルの確定分離、`Esc` 同一トークン再非表示、世代逆転防止も守る。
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
          HarnessCatalogLoader.loadRuntime(
            userRoot: env.userRoot, repositoryPath: cwd, workspaceId: nil, config: snapshot
          ).runtime.skills
        }.value
      }
    )
    let stream = HarnessStreamModel.preview(
      screenMode: .stream(banner: nil), cwd: env.repoRoot.path, actions: actions)
    stream.configurePreviewInteraction(isLive: true)
    stream.focusCoordinator.setSimulatedFocus(.composer)
    let composer = stream.composer

    // 同期即表示: "/" 入力直後に /model が即時表示される。
    composer.updateDraftFromUser("/")
    XCTAssertEqual(composer.slashCandidates.first?.name, "model")
    XCTAssertEqual(composer.slashCandidates.first?.kind, .command)

    // 非同期読込完了: 信頼済み有効スキルのみ（未信頼・不正スキルは除外、上書き印付き）。
    pumpMain(
      until: { composer.slashCandidates.count == 4 }, timeout: Support.timeout,
      "信頼済みスキル 3 件＋/model が揃う")
    // 確認待ち中は /model だけを補完候補から除外し、信頼済みスキルはそのまま維持する。
    composer.sync(cwd: env.repoRoot.path, canCompose: true, canInterrupt: false, hasInquiries: true)
    XCTAssertEqual(
      Set(composer.slashCandidates.map(\.name)), ["shared", "repo-trusted", "user-only"],
      "確認待ち中は /model を除外しつつ信頼済みスキル候補を維持する")
    composer.sync(
      cwd: env.repoRoot.path, canCompose: true, canInterrupt: false, hasInquiries: false)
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
    XCTAssertNil(byName["repo-untrusted"], "未信頼リポジトリスキルは `/` 補完に出さない")
    XCTAssertNil(byName["Invalid Name"], "不正スキルは `/` 補完に出さない")

    verifySlashFilteringTriggersAndEscDismiss(
      composer: composer, cwd: env.repoRoot.path, modelPaletteOpened: { modelPaletteOpened })
    verifySlashAsyncGenerationGuard()
  }

  // MARK: - Shared Helpers

  struct LiveStreamFixture {
    let hub: HarnessHub
    let body: HarnessTabBody
    let stream: HarnessStreamModel
  }

  func makeLiveStream(
    provider: HarnessContextProvider,
    actions: HarnessStreamActions
  ) throws -> LiveStreamFixture {
    let hub = try Support.awaitMain {
      try await HarnessHub.start(Support.makeOptions(contextProvider: provider))
    }
    let body = HarnessTabBody(
      conversationId: try XCTUnwrap(UUID(uuidString: hub.conversationId)),
      cwd: hub.cwd, hostView: HarnessTabHostView(), binding: .fresh())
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
      at: repoRoot.appendingPathComponent(".orbe/skills/repo-untrusted/SKILL.md"),
      name: "repo-untrusted", desc: "untrusted")
    try writeSkill(
      at: repoRoot.appendingPathComponent(".orbe/skills/Invalid Name/SKILL.md"),
      name: "Invalid Name", desc: "invalid")

    let store = HarnessConfigStore.open()
    let full = HarnessCatalogLoader.load(
      userRoot: userRoot, repositoryPath: repoRoot.path, workspaceId: nil, configStore: store)
    let scope = try XCTUnwrap(full.full.repositoryTarget?.scope)
    for name in ["shared", "repo-trusted"] {
      let entry = try XCTUnwrap(
        full.full.skills.first { $0.source == .repository && $0.name == name })
      try store.setTrust(
        scope: scope, kind: .skill, name: name, digestSHA256: try XCTUnwrap(entry.digestSHA256))
    }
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
    // 絞り込み: 先頭一致優先 → 部分一致（大小非区別）+ クエリ変化時の先頭 0 リセット。
    composer.updateDraftFromUser("/S")
    XCTAssertEqual(
      composer.slashCandidates.map(\.name), ["shared", "repo-trusted", "user-only"],
      "大文字 /S でも先頭一致 shared を部分一致 repo-trusted / user-only より先頭に並べる")
    XCTAssertEqual(composer.slashSelectedIndex, 0)

    // ↑/↓ 循環移動と履歴より補完優先、at: nil による非 0 選択確定。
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

    // "/" 初期選択 (/model) から "/r" 絞り込みでも先頭一致 repo-trusted が 0 番目に選ばれる。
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

    // Esc で閉じた同一文字列は再同期で再表示されないが、文字変更で再表示される。
    composer.updateDraftFromUser("/mo")
    XCTAssertTrue(composer.isSlashPopupOpen)
    composer.dismissSlashPopup()
    XCTAssertFalse(composer.isSlashPopupOpen)
    composer.sync(cwd: cwd, canCompose: true, canInterrupt: false, hasInquiries: false)
    XCTAssertFalse(composer.isSlashPopupOpen, "Esc で閉じた同一トークンは再表示しない")
    composer.updateDraftFromUser("/mod")
    XCTAssertTrue(composer.isSlashPopupOpen, "トークン変更で補完が再活性化する")

    // IME 変換中は補完を閉じる。
    composer.setComposing(true)
    XCTAssertFalse(composer.isSlashPopupOpen, "IME 変換中は `/` 補完を表示しない")
    composer.setComposing(false)
    XCTAssertTrue(composer.isSlashPopupOpen)

    // 確定分離: /model は Tab で "/model "、Enter/Click で空＋パレット。スキルは全経路で "/<name> "。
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
    let staleSkill = HarnessRuntimeSkill(
      definition: HarnessSkillDefinition(name: "stale-old", directory: "/old", body: ""),
      description: "stale", source: .user, overridesUser: false)
    let freshSkill = HarnessRuntimeSkill(
      definition: HarnessSkillDefinition(name: "fresh-new", directory: "/new", body: ""),
      description: "\u{1B}[31mfresh\u{202E}\nline2\u{E0041}\u{1B}[0m", source: .user,
      overridesUser: false)

    let actions = HarnessStreamActions(loadTrustedSkills: { _ in
      callCount += 1
      let idx = callCount
      if idx == 1 {
        // 本番の Task.detached ファイル走査と同様に cancel 直後には戻らず遅着する状況を再現する。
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
