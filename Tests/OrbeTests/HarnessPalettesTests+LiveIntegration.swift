import AppKit
import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessPalettesTests {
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

    let same = HarnessModelTargetStub().makePalette()
    same.tap("claude/option/claude-sonnet-4-6")
    XCTAssertEqual(
      same.statusBand,
      .submitting(LocalizationStore(language: .ja).string(.harnessModelBlockerSwitching)))
  }

  func testModelPaletteBlockedOpenUnlockAndDetachedResultRoute() {
    let stub = HarnessModelTargetStub(
      state: DesignSceneFixtures.harnessModelTargetState(
        modelSwitchBlocker: .switching, cliSelectionBlocker: .switching))
    let palette = stub.makePalette()
    XCTAssertNil(palette.selectedId, "切替不可の間は、effort を変えられない現在モデルに選択を置かない")
    XCTAssertEqual(
      palette.statusBand,
      .blocked(LocalizationStore(language: .ja).string(.harnessModelBlockerSwitching)))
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

  func testModelPaletteStageOneAndStageTwoBlockers() throws {
    let loc = LocalizationStore(language: .ja)
    let stub = HarnessModelTargetStub()
    let palette = stub.makePalette()
    var captions: Set<String> = []
    for blocker in [
      HarnessModelSwitchBlocker.closing, .switching, .effortChanging, .approvalPolicySwitching,
      .notReady,
    ] {
      stub.state = DesignSceneFixtures.harnessModelTargetState(
        modelSwitchBlocker: blocker, cliSelectionBlocker: .init(blocker))
      palette.sync()
      guard case .blocked(let caption) = palette.statusBand else {
        return XCTFail("blocker \(blocker) の理由を状態帯へ出す")
      }
      captions.insert(caption)
      XCTAssertTrue(
        palette.content.rows.allSatisfy { !$0.isEnabled },
        "Stage 1 ブロック中は全モデル行を止める")
      XCTAssertEqual(
        palette.content.sections.first { $0.kind == .agy }?.headerFetchAction, .fetch,
        "切替を伴わないモデル候補の取得は見出しに残す")
      XCTAssertTrue(palette.content.sections.allSatisfy { $0.blockReason == nil })
    }
    XCTAssertEqual(captions.count, 5, "排他ブロックの種別ごとに異なる理由文言を表示する")

    for (blocker, key) in [
      (HarnessParentHandoffBlocker.pendingInquiries, L10nKey.harnessModelPopoverBlockedInquiries),
      (.activeChildrenOrWaits, .harnessModelPopoverBlockedChildren),
    ] {
      stub.state = DesignSceneFixtures.harnessModelTargetState(cliSelectionBlocker: blocker)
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
      XCTAssertEqual(sections[.agy]?.headerFetchAction, .fetch)
    }
  }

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

  func testWindowControllerPalettesLiveSyncSubmitModelAndOverlayReplacementRelease() throws {
    let provider = StubHarnessContextProvider()
    provider.registerAgent(
      HarnessAgentDefinition(
        identity: HarnessAgentIdentity(name: "worker", source: .user),
        instructions: "work"))
    let env = try makeLivePaletteWindow("ws-live-pal", contextProvider: provider)
    let (wc, tab, hub) = (env.wc, env.tab, env.hub)
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
    }

    try verifyCommandMToggle(wc: wc, tab: tab)
    try verifyDetachedResultRoute(wc: wc, tab: tab)
    try verifyModelPaletteLiveSyncAndSubmit(wc: wc, tab: tab, hub: hub)
    try verifyBannerCannotOpenModelPaletteWhileRewinding(wc: wc, tab: tab)
    try verifySessionsPaletteLiveSyncAndOverlayReplacementRelease(wc: wc, tab: tab, hub: hub)
  }

  private func commandM(repeating: Bool = false) throws -> NSEvent {
    try XCTUnwrap(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: 0,
        context: nil, characters: "m", charactersIgnoringModifiers: "m", isARepeat: repeating,
        keyCode: 46))
  }

  private func verifyCommandMToggle(wc: WindowController, tab: WorkspaceTab) throws {
    let stream = try XCTUnwrap(wc.harnessHost(of: tab)?.streamModel)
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

  private func verifyDetachedResultRoute(wc: WindowController, tab: WorkspaceTab) throws {
    let stream = try XCTUnwrap(wc.harnessHost(of: tab)?.streamModel)
    wc.showHarnessModelPalette(for: tab)
    let first = try XCTUnwrap(wc.model.harnessModelPalette)
    let route = try XCTUnwrap(first.makeDetachedResultRoute?())
    wc.dismissPalette()
    route(.rejected("親 CLI を切り替えられませんでした。"))
    XCTAssertEqual(stream.transientHandoffError, "親 CLI を切り替えられませんでした。")

    stream.openModelPalette()
    XCTAssertNil(stream.transientHandoffError, "モデルポップオーバーを開き直すと一時エラーを消す")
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
    var palette = try XCTUnwrap(wc.model.harnessModelPalette)
    let claudeRows = { palette.content.rows.filter { $0.kind == .claude } }
    XCTAssertEqual(
      claudeRows().map(\.id), ["claude/option/fake-small", "claude/option/fake-large"])
    XCTAssertNil(palette.statusBand)
    XCTAssertTrue(claudeRows().allSatisfy(\.isEnabled))

    palette = try verifyModelSelectionDuringATurn(wc: wc, tab: tab, hub: hub, opened: palette)
    palette.tap("claude/option/fake-large")
    pumpMain(
      until: { wc.model.overlay == .none && hub.sessionSnapshot(id: "s1")?.model == "fake-large" },
      timeout: Support.timeout, "同一 CLI の確定は hub.setModel でモデルを切り替えて自動閉鎖する")
    XCTAssertNil(wc.model.harnessModelPalette)

    wc.showHarnessModelPalette(for: tab)
    XCTAssertEqual(wc.model.overlay, .harnessModelPalette)
    let openedModelPalette = try XCTUnwrap(wc.model.harnessModelPalette)
    var modelDismissed = false
    openedModelPalette.onDismiss = { modelDismissed = true }
    let stream = try XCTUnwrap(wc.harnessHost(of: tab)?.streamModel)
    let liveApprovalTarget = HarnessApprovalPolicyPaletteTarget.live(stream: stream, hub: hub)
    let liveApprovalPalette = try XCTUnwrap(
      HarnessApprovalPolicyPaletteModel(
        workspaceId: wc.current.id, tabId: tab.id, target: liveApprovalTarget,
        localization: wc.localization))
    var approvalDismissed = false
    liveApprovalPalette.onDismiss = { approvalDismissed = true }

    hub.submitHuman("!permission dismiss-model-popover")
    let perm = try Support.waitForPermission(
      in: hub, title: "dismiss-model-popover", sessionId: "s1")
    pumpMain(
      until: { wc.model.overlay == .none && wc.model.harnessModelPalette == nil },
      timeout: Support.timeout, "確認待ち到着でモデルポップオーバーが自動で閉じる")
    openedModelPalette.sync()
    XCTAssertTrue(modelDismissed, "確認待ち中はモデル live target の readState が nil となり sync で自動閉鎖する")
    liveApprovalPalette.sync()
    XCTAssertTrue(approvalDismissed, "確認待ち中は承認ポリシー live target の readState が nil となり sync で自動閉鎖する")
    XCTAssertNil(
      HarnessApprovalPolicyPaletteModel(
        workspaceId: wc.current.id, tabId: tab.id, target: liveApprovalTarget,
        localization: wc.localization),
      "確認待ち中は承認ポリシー live target でパレットを新規生成できない")
    try hub.answer(inquiryId: perm.id, with: .permission(optionId: "allow"))
    pumpMain(until: { hub.inquiries.isEmpty && !hub.hasRunningTurn }, timeout: Support.timeout)
    XCTAssertNotNil(
      liveApprovalTarget.readState(), "対照: 確認待ち解消後は承認ポリシー live target の readState が復帰する")
  }

  private func verifyModelSelectionDuringATurn(
    wc: WindowController, tab: WorkspaceTab, hub: HarnessHub, opened: HarnessModelPaletteModel
  ) throws -> HarnessModelPaletteModel {
    var palette = opened
    hub.submitHuman("!hang")
    pumpMain(until: { hub.rootSession.turn != nil }, timeout: Support.timeout, "ターンの開始")
    palette.sync()
    XCTAssertNil(palette.statusBand)
    XCTAssertTrue(
      palette.content.rows.filter { $0.kind == .claude }.allSatisfy(\.isEnabled),
      "ターン進行中もモデルを選べる")
    for (model, next) in [("fake-large", "fake-large"), ("fake-small", nil)] {
      palette.tap("claude/option/\(model)")
      pumpMain(
        until: { wc.model.overlay == .none }, timeout: Support.timeout, "確定して閉じる")
      XCTAssertEqual(hub.nextTurnModel?.selection.modelId, next)
      XCTAssertEqual(hub.rootSession.currentModel, "fake-small")
      wc.showHarnessModelPalette(for: tab)
      palette = try XCTUnwrap(wc.model.harnessModelPalette)
      XCTAssertEqual(palette.selectedId, "claude/option/\(model)", "選んだモデルにチェックを付けて開く")
    }
    _ = hub.interrupt()
    pumpMain(until: { !hub.isRootTurnActive }, timeout: Support.timeout, "ターンの終了")
    return palette
  }

  private func verifyBannerCannotOpenModelPaletteWhileRewinding(
    wc: WindowController, tab: WorkspaceTab
  ) throws {
    let stream = try XCTUnwrap(wc.harnessHost(of: tab)?.streamModel)
    let selectModelInBanner = stream.actions.onOpenModelPalette
    stream.beginRewind()
    XCTAssertTrue(stream.isRewinding, "前提: 戻す発話を選んでいる")

    selectModelInBanner()
    XCTAssertEqual(wc.model.overlay, .none)

    stream.cancelRewind()
    selectModelInBanner()
    XCTAssertEqual(wc.model.overlay, .harnessModelPalette)
    wc.dismissPalette()
  }

  private func verifySessionsPaletteLiveSyncAndOverlayReplacementRelease(
    wc: WindowController,
    tab: WorkspaceTab,
    hub: HarnessHub
  ) throws {
    wc.showHarnessSessionsPalette(for: tab)
    let sp = try XCTUnwrap(wc.model.harnessSessionsPalette)
    XCTAssertEqual(sp.rows.map(\.summary.id), ["s1"])

    let spawnLine = try Support.toolLine("Agent", ["agent": "worker", "prompt": "live-sync"])
    hub.submitHuman(spawnLine)
    pumpMain(
      until: { sp.rows.contains { $0.summary.id == "s2" } },
      timeout: Support.timeout, "開いている sessions ポップオーバーが子生成をライブ反映する")
    Support.waitForOutcomes(in: hub, atLeast: 2)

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
