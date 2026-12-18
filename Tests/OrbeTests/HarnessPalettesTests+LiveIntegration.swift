import AppKit
import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 統合モデルポップオーバーの拒否後の再送信と選択保持・切替不可中の初期選択・閉じたあとに届いた結果の受け口・
/// エラーの無害化、ライブ候補更新での錨追従と消失時の戻り先、および実 `WindowController` 上の
/// `syncOpenHarnessPalettes` ライブ追従・`hub.setModel` 委譲・`⌘M` 開閉・他オーバーレイ差し替え時の解放を守る。
extension HarnessPalettesTests {
  /// 先頭以外の候補の拒否後も選択を保って同じ候補を再送信でき、無害化後に空になる理由は既定文言へ戻す。
  func testModelPaletteErrorResubmitStabilityAndSanitization() throws {
    let stub = HarnessModelTargetStub()
    stub.results = [
      .rejected("\u{001B}[31mBad\u{202E}Err\nLine2"), .rejected("\u{202E}\u{0007}\n"),
    ]
    let palette = stub.makePalette()
    var dismissed = 0
    palette.onDismiss = { dismissed += 1 }

    let target = "codex/option/gpt-5.4-mini"
    palette.tap(target)
    XCTAssertEqual(
      palette.statusBand,
      .submitting(LocalizationStore(language: .ja).string(.harnessModelPopoverHandingOff)),
      "別 CLI への確定中は親ハンドオフ中を示す")
    XCTAssertTrue(palette.content.rows.allSatisfy { !$0.isEnabled || $0.style == .setup })
    pumpMain(until: { palette.lastError != nil })
    XCTAssertEqual(palette.statusBand, .failure("BadErr Line2"))
    XCTAssertEqual(palette.selectedId, target, "拒否後も確定した候補に選択を保つ")
    palette.activate()
    pumpMain(until: { stub.applied.count == 2 && !palette.isSubmitting })
    XCTAssertEqual(
      palette.lastError, LocalizationStore(language: .ja).string(.harnessModelPaletteErrorFallback),
      "無害化後に空になる理由は既定文言へ戻す")
    palette.activate()
    pumpMain(until: { dismissed == 1 })
    XCTAssertEqual(
      stub.applied,
      Array(repeating: .init(kind: .codex, model: .explicit("gpt-5.4-mini")), count: 3))

    // 同一 CLI 内の確定中はモデル切替中を示す。
    let same = HarnessModelTargetStub().makePalette()
    same.tap("claude/option/claude-sonnet-4-6")
    XCTAssertEqual(
      same.statusBand,
      .submitting(LocalizationStore(language: .ja).string(.harnessModelBlockerSwitching)))
  }

  /// 切替不可で開いたときは選択を置かず、解除で現在モデルへ戻る。閉じたあとに完了した結果は確定時の受け口へ回す。
  func testModelPaletteBlockedOpenUnlockAndDetachedResultRoute() {
    let stub = HarnessModelTargetStub(
      state: DesignSceneFixtures.harnessModelTargetState(
        modelSwitchBlocker: .turnActive, parentHandoffBlocker: .turnActive))
    let palette = stub.makePalette()
    XCTAssertNil(palette.selectedId, "切替不可の間は選択を置かない")
    XCTAssertEqual(
      palette.statusBand,
      .blocked(LocalizationStore(language: .ja).string(.harnessModelBlockerTurnActive)))
    stub.state = DesignSceneFixtures.harnessModelTargetState()
    palette.sync()
    XCTAssertEqual(palette.selectedId, "claude/option/claude-opus-4-7", "解除で現在モデルへ戻る")

    var routed: [HarnessModelTargetResult] = []
    var dismissed = 0
    palette.onDismiss = { dismissed += 1 }
    palette.isFront = { false }
    palette.makeDetachedResultRoute = { { routed.append($0) } }
    palette.tap("codex/option/gpt-5.4")
    pumpMain(until: { !routed.isEmpty })
    XCTAssertEqual(routed, [.switched(kind: .codex, model: nil)])
    XCTAssertEqual(dismissed, 0, "前面に居ないポップオーバーは結果を反映しない")

    let reopened = HarnessModelTargetStub().makePalette()
    reopened.applyExternalResult(.rejected("\u{202E}拒否"))
    XCTAssertEqual(reopened.lastError, "拒否", "開き直した前面のポップオーバーが届いた拒否を表示する")
  }

  /// 選択の段階別ブロック。モデル切替不可（Stage 1）は全 CLI のモデル行を止め、別 CLI だけを止める理由
  /// （Stage 2）は現在の CLI を残して他 CLI の行を止め、見出しに理由を出す。
  func testModelPaletteStageOneAndStageTwoBlockers() throws {
    let loc = LocalizationStore(language: .ja)
    let stub = HarnessModelTargetStub()
    let palette = stub.makePalette()
    var captions: Set<String> = []
    for blocker in [
      HarnessModelSwitchBlocker.closing, .switching, .approvalPolicySwitching, .notReady,
      .turnActive,
    ] {
      stub.state = DesignSceneFixtures.harnessModelTargetState(
        modelSwitchBlocker: blocker, parentHandoffBlocker: .init(blocker))
      palette.sync()
      guard case .blocked(let caption) = palette.statusBand else {
        return XCTFail("blocker \(blocker) の理由を状態帯へ出す")
      }
      captions.insert(caption)
      XCTAssertTrue(palette.content.rows.allSatisfy { !$0.isEnabled })
      XCTAssertTrue(palette.content.sections.allSatisfy { $0.blockReason == nil })
    }
    XCTAssertEqual(captions.count, 5, "排他ブロック 5 種が個別の理由文言を表示する")

    for (blocker, key) in [
      (HarnessParentHandoffBlocker.pendingInquiries, L10nKey.harnessModelPopoverBlockedInquiries),
      (.activeChildrenOrWaits, .harnessModelPopoverBlockedChildren),
    ] {
      stub.state = DesignSceneFixtures.harnessModelTargetState(parentHandoffBlocker: blocker)
      palette.sync()
      XCTAssertNil(palette.statusBand)
      let sections = Dictionary(
        uniqueKeysWithValues: palette.content.sections.map { ($0.kind, $0) })
      XCTAssertNil(sections[.claude]?.blockReason)
      XCTAssertTrue(try XCTUnwrap(sections[.claude]).rows.allSatisfy(\.isEnabled))
      for kind in [HarnessAgentKind.codex, .agy] {
        let section = try XCTUnwrap(sections[kind])
        XCTAssertEqual(section.blockReason, loc.string(key))
        XCTAssertTrue(section.rows.allSatisfy { !$0.isEnabled })
      }
    }
  }

  /// ライブ候補の更新では `.pointer` のまま選択候補へ追従し、選択候補が消えたら現在モデルへ戻る。
  func testModelPaletteLivePointerAnchorAndDisappearFallback() {
    let stub = HarnessModelTargetStub()
    let palette = stub.makePalette()
    palette.modality = .pointer
    palette.hover("codex/option/gpt-5.4-mini")
    stub.options[.codex] = DesignSceneFixtures.harnessCatalogOptions([
      "gpt-5.5", "gpt-5.4", "gpt-5.4-mini",
    ])
    palette.sync()
    XCTAssertEqual(palette.selectedId, "codex/option/gpt-5.4-mini", "先頭に候補が増えても選択候補へ追従する")
    XCTAssertEqual(palette.modality, .pointer, "ライブ更新の錨復元で .pointer を奪わない")

    stub.options[.codex] = DesignSceneFixtures.harnessCatalogOptions(["gpt-5.5"])
    palette.sync()
    XCTAssertEqual(palette.selectedId, "claude/option/claude-opus-4-7", "選択候補が消えたら現在モデルへ戻る")
  }

  /// 実 `WindowController` で `syncOpenHarnessPalettes` のライブ追従・同一 CLI 確定の `hub.setModel` 委譲・
  /// `⌘M` の開閉トグル・別オーバーレイ差し替え時の `didSet` 解放を検証する。
  func testWindowControllerPalettesLiveSyncSubmitModelAndOverlayReplacementRelease() throws {
    let dir = TestScratch.caseDir.appendingPathComponent("ws-live-pal", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let file = WorkspacesFile(
      version: WorkspacePersistence.version, activeWorkspace: 0,
      workspaces: [
        WorkspaceState(
          name: "ws", rootPath: dir.path, activeTab: 0, tabs: [.terminal(cwd: dir.path)])
      ])
    try JSONEncoder().encode(file).write(to: workspacesFile())

    let window = OrbeWindowFake()
    window.isKey = true
    let wc = WindowController(window: window)
    wc.browserView.reduceMotion = true
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }

    let provider = StubHarnessContextProvider()
    provider.registerRole(
      HarnessRoleDefinition(
        identity: HarnessRoleIdentity(name: "worker", source: .user),
        prompt: "work"))

    let opened = try XCTUnwrap(wc.openHarnessTab(workspaceIndex: 0, cwd: dir.path, selects: true))
    let tab = try XCTUnwrap(wc.controlResolveTab(opened.tabId))
    let body = try XCTUnwrap(tab.harnessBody)
    body.cancelResumeTask()
    let hub = try Support.awaitMain {
      try await wc.harnessHubRegistry.openNew(
        Support.makeOptions(
          conversationId: body.conversationId.uuidString, cwd: dir.path,
          workspaceId: wc.current.id, workspaceRootPath: dir.path,
          contextProvider: provider, store: wc.harnessConversationStore))
    }
    body.attachHub(hub)
    flush(window)

    try verifyCommandMToggle(wc: wc, tab: tab)
    try verifyDetachedResultRoute(wc: wc, tab: tab)
    try verifyModelPaletteLiveSyncAndSubmit(wc: wc, tab: tab, hub: hub)
    try verifySessionsPaletteLiveSyncAndOverlayReplacementRelease(wc: wc, tab: tab, hub: hub)
  }

  // MARK: - Helpers

  private func commandM(repeating: Bool = false) throws -> NSEvent {
    try XCTUnwrap(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: 0,
        context: nil, characters: "m", charactersIgnoringModifiers: "m", isARepeat: repeating,
        keyCode: 46))
  }

  private func verifyCommandMToggle(wc: WindowController, tab: WorkspaceTab) throws {
    let stream = try XCTUnwrap(tab.harnessBody?.hostView.streamModel)
    XCTAssertTrue(stream.handleKeyEquivalent(try commandM()))
    XCTAssertEqual(wc.model.overlay, .harnessModelPalette, "⌘M でモデルポップオーバーを開く")
    XCTAssertEqual(stream.activePopoverKind, .model)
    XCTAssertTrue(wc.handleOverlayKey(try commandM(repeating: true)))
    XCTAssertEqual(wc.model.overlay, .harnessModelPalette, "押し続けの ⌘M では閉じない")
    XCTAssertTrue(wc.handleOverlayKey(try commandM()))
    XCTAssertEqual(wc.model.overlay, .none, "開いている間の ⌘M で閉じる")
    XCTAssertNil(stream.activePopoverKind)
    XCTAssertFalse(wc.handleOverlayKey(try commandM()), "閉じている間はウィンドウ側で ⌘M を扱わない")
  }

  /// 閉じた後に完了した切替の失敗は一時バナーへ出し、確定後に中断した場合は出さない。開き直した前面のポップオーバーには直接渡す。
  private func verifyDetachedResultRoute(wc: WindowController, tab: WorkspaceTab) throws {
    let stream = try XCTUnwrap(tab.harnessBody?.hostView.streamModel)
    wc.showHarnessModelPalette(for: tab)
    let first = try XCTUnwrap(wc.model.harnessModelPalette)
    let route = try XCTUnwrap(first.makeDetachedResultRoute?())
    wc.dismissPalette()
    route(.rejected("親 CLI を切り替えられませんでした。"))
    XCTAssertEqual(stream.transientHandoffError, "親 CLI を切り替えられませんでした。")
    stream.clearTransientHandoffError()

    wc.showHarnessModelPalette(for: tab)
    let second = try XCTUnwrap(wc.model.harnessModelPalette)
    let interrupted = try XCTUnwrap(second.makeDetachedResultRoute?())
    let reopenedRoute = try XCTUnwrap(second.makeDetachedResultRoute?())
    wc.dismissPalette()
    stream.interruptGeneration &+= 1
    interrupted(.rejected("中断後の失敗"))
    XCTAssertNil(stream.transientHandoffError, "確定後に中断した会話には失敗を出さない")

    wc.showHarnessModelPalette(for: tab)
    let front = try XCTUnwrap(wc.model.harnessModelPalette)
    reopenedRoute(.rejected("前面へ渡す失敗"))
    XCTAssertEqual(front.lastError, "前面へ渡す失敗", "開き直した前面のポップオーバーへ結果を渡す")
    XCTAssertNil(stream.transientHandoffError)
    wc.dismissPalette()
  }

  private func verifyModelPaletteLiveSyncAndSubmit(
    wc: WindowController,
    tab: WorkspaceTab,
    hub: HarnessHub
  ) throws {
    wc.showHarnessModelPalette(for: tab)
    let palette = try XCTUnwrap(wc.model.harnessModelPalette)
    let claudeRows = { palette.content.rows.filter { $0.kind == .claude } }
    XCTAssertEqual(
      claudeRows().map(\.id), ["claude/option/fake-small", "claude/option/fake-large"])
    XCTAssertNil(palette.statusBand)
    XCTAssertTrue(claudeRows().allSatisfy(\.isEnabled))

    // 進行中ターン開始で開いているポップオーバーがライブ同期されて切替不可になる。
    hub.submitHuman("!permission block-model-sync")
    let perm = try Support.waitForPermission(
      in: hub, title: "block-model-sync", sessionId: "s1")
    pumpMain(
      until: { palette.statusBand != nil && claudeRows().allSatisfy { !$0.isEnabled } },
      timeout: Support.timeout, "開いているモデルポップオーバーが turnActive へライブ同期される")

    try hub.answer(inquiryId: perm.id, with: .permission(optionId: "allow"))
    pumpMain(
      until: { palette.statusBand == nil && claudeRows().allSatisfy(\.isEnabled) },
      timeout: Support.timeout, "ターン完了後にモデルポップオーバーが再び選べる")

    palette.tap("claude/option/fake-large")
    pumpMain(
      until: { wc.model.overlay == .none && hub.sessionSnapshot(id: "s1")?.model == "fake-large" },
      timeout: Support.timeout, "同一 CLI の確定は hub.setModel でモデルを切り替えて自動閉鎖する")
    XCTAssertNil(wc.model.harnessModelPalette)
  }

  private func verifySessionsPaletteLiveSyncAndOverlayReplacementRelease(
    wc: WindowController,
    tab: WorkspaceTab,
    hub: HarnessHub
  ) throws {
    wc.showHarnessSessionsPalette(for: tab)
    let sp = try XCTUnwrap(wc.model.harnessSessionsPalette)
    XCTAssertEqual(sp.rows.map(\.summary.id), ["s1"])

    let spawnLine = try Support.toolLine("Agent", ["role": "worker", "prompt": "live-sync"])
    hub.submitHuman(spawnLine)
    pumpMain(
      until: { sp.rows.contains { $0.summary.id == "s2" } },
      timeout: Support.timeout, "開いている sessions ポップオーバーが子生成をライブ反映する")
    Support.waitForOutcomes(in: hub, atLeast: 2)

    // 別オーバーレイ差し替え時の didSet 解放（sessions → help、model → settingsPalette）。
    wc.showHelp()
    XCTAssertEqual(wc.model.overlay, .help)
    XCTAssertNil(wc.model.harnessSessionsPalette, "別オーバーレイ差し替えで sessions ポップオーバーを解放する")
    wc.dismissPalette()

    wc.showHarnessModelPalette(for: tab)
    XCTAssertNotNil(wc.model.harnessModelPalette)
    wc.showSettingsPalette()
    XCTAssertEqual(wc.model.overlay, .settingsPalette)
    XCTAssertNil(wc.model.harnessModelPalette, "別オーバーレイ差し替えで model ポップオーバーを解放する")
  }
}
