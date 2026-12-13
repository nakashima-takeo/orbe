import AppKit
import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// `model` パレットのエラー再送信時選択位置安定・ブロック解除時錨維持・表示無害化（生 ID 送信）、
/// および実 `WindowController` 上の `syncOpenHarnessPalettes` ライブ追従・`onSubmitModel -> hub.setModel`・
/// 他オーバーレイ差し替え時の `didSet` 解放を守る。
extension HarnessPalettesTests {
  /// エラー再送信時の選択位置安定、ブロック中初期選択の解除後維持、および候補名・エラーの無害化（生 ID 送信）を守る。
  func testModelPaletteErrorResubmitStabilityBlockerUnlockAndSanitization() {
    let choice = HarnessModelChoice(
      configId: "model", currentValue: "m2",
      options: [
        HarnessACPSelectOption(value: "m0", name: "Model 0"),
        HarnessACPSelectOption(value: "m1", name: "Model 1"),
        HarnessACPSelectOption(value: "m2", name: "Model 2"),
      ])
    let palette = HarnessModelPaletteModel(
      workspaceId: UUID(), tabId: 1,
      snapshot: .init(kind: .claude, currentModel: "m2", choice: choice, blocker: nil),
      localization: LocalizationStore(language: .ja))

    var submitted: [String] = []
    var dismissed = 0
    palette.onSubmitModel = { target in
      submitted.append(target)
      if submitted.count == 1 { return .rejected("fail-1") }
      if submitted.count == 2 { return .rejected("fail-2") }
      return .switched(target)
    }
    palette.onDismiss = { dismissed += 1 }

    // 1. 非先頭 m1 拒否 → failure 行追加後も m1（行 2）に留まり、そのまま再送信・再拒否・成功まで m1 を維持する。
    palette.render.place(1)
    palette.activate()
    pumpMain(until: { palette.lastError == "fail-1" })
    XCTAssertTrue(palette.render.rows[0].failure)
    XCTAssertEqual(palette.render.selected, 2, "failure 行追加後も直前選択の m1 を維持する")
    palette.activate()
    pumpMain(until: { palette.lastError == "fail-2" })
    XCTAssertEqual(submitted, ["m1", "m1"], "再送信でも先頭 m0 へ落ちず m1 を送る")
    XCTAssertEqual(palette.render.selected, 2)
    palette.activate()
    pumpMain(until: { dismissed == 1 })
    XCTAssertEqual(submitted, ["m1", "m1", "m1"])

    // 2. ブロック中オープン時の初期選択 m1 が別ブロック遷移・解除後も維持される（enabled フィルタで 0 へ飛ばない）。
    let blocked = HarnessModelPaletteModel(
      workspaceId: UUID(), tabId: 1,
      snapshot: .init(kind: .claude, currentModel: "m1", choice: choice, blocker: .turnActive),
      localization: LocalizationStore(language: .ja))
    XCTAssertEqual(blocked.render.selected, 1, "ブロック中でも現在モデル m1 を初期選択に保つ")
    blocked.update(
      snapshot: .init(kind: .claude, currentModel: "m1", choice: choice, blocker: .switching))
    XCTAssertEqual(blocked.render.selected, 1, "ブロック中の再構築でも m1 錨を落とさない")
    blocked.update(
      snapshot: .init(kind: .claude, currentModel: "m1", choice: choice, blocker: nil))
    XCTAssertEqual(blocked.render.selected, 1, "ブロック解除後も m1 選択を維持する")

    // 3. 候補名・値・エラーの Bidi/ANSI/改行無害化と、送信時の生値維持。
    verifyModelPaletteSanitizationAndRawSubmit()
  }

  /// 実 `WindowController` で `syncOpenHarnessPalettes` のライブ追従・`onSubmitModel -> hub.setModel`・
  /// 別オーバーレイ差し替え時の `didSet` 解放を検証する。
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

    try verifyModelPaletteLiveSyncAndSubmit(wc: wc, tab: tab, hub: hub)
    try verifySessionsPaletteLiveSyncAndOverlayReplacementRelease(wc: wc, tab: tab, hub: hub)
  }

  // MARK: - Helpers

  private func verifyModelPaletteSanitizationAndRawSubmit() {
    let rawValue = "raw\u{202E}id\n1"
    let dirtyChoice = HarnessModelChoice(
      configId: "model", currentValue: "other",
      options: [
        HarnessACPSelectOption(value: rawValue, name: "Safe\u{202E}Name\n\u{001B}[31m")
      ])
    let palette = HarnessModelPaletteModel(
      workspaceId: UUID(), tabId: 1,
      snapshot: .init(kind: .claude, currentModel: "other", choice: dirtyChoice, blocker: nil),
      localization: LocalizationStore(language: .ja))
    let row = palette.render.rows[0]
    XCTAssertFalse(row.label.contains("\u{202E}"))
    XCTAssertFalse(row.label.contains("\u{001B}"))
    XCTAssertFalse(row.label.contains("\n"))
    let detail = row.detail ?? ""
    XCTAssertFalse(detail.contains("\u{202E}"))
    XCTAssertFalse(detail.contains("\n"))

    var receivedRaw: [String] = []
    palette.onSubmitModel = { target in
      receivedRaw.append(target)
      return .rejected("\u{001B}[31mBad\u{202E}Err\nLine2")
    }
    palette.activate()
    pumpMain(until: { palette.lastError != nil })
    XCTAssertEqual(receivedRaw, [rawValue], "送信時は表示無害化前の生モデル ID を渡す")
    let err = palette.lastError ?? ""
    XCTAssertFalse(err.contains("\u{202E}"))
    XCTAssertFalse(err.contains("\u{001B}"))
    XCTAssertFalse(err.contains("\n"))
  }

  private func verifyModelPaletteLiveSyncAndSubmit(
    wc: WindowController,
    tab: WorkspaceTab,
    hub: HarnessHub
  ) throws {
    wc.showHarnessModelPalette(for: tab)
    let palette = try XCTUnwrap(wc.model.harnessModelPalette)
    XCTAssertEqual(palette.filteredOptions.map(\.value), ["fake-small", "fake-large"])
    XCTAssertTrue(palette.render.caption.isEmpty)
    XCTAssertTrue(palette.render.rows.allSatisfy(\.enabled))

    // 進行中ターン開始で開いている model パレットがライブ同期されて無効化される。
    hub.submitHuman("!permission block-model-sync")
    let perm = try Support.waitForPermission(
      in: hub, title: "block-model-sync", sessionId: "s1")
    pumpMain(
      until: { !palette.render.caption.isEmpty && palette.render.rows.allSatisfy { !$0.enabled } },
      timeout: Support.timeout, "開いている model パレットが turnActive へライブ同期される")

    // ターン終了で再有効化 → fake-large を activate すると hub.setModel 経由で切替完了・閉鎖。
    try hub.answer(inquiryId: perm.id, with: .permission(optionId: "allow"))
    pumpMain(
      until: { palette.render.caption.isEmpty && palette.render.rows.allSatisfy(\.enabled) },
      timeout: Support.timeout, "ターン完了後に model パレットが再有効化される")

    palette.render.place(1)  // fake-large
    palette.activate()
    pumpMain(
      until: { wc.model.overlay == .none && hub.sessionSnapshot(id: "s1")?.model == "fake-large" },
      timeout: Support.timeout, "onSubmitModel -> hub.setModel でモデル切替して自動閉鎖する")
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
      timeout: Support.timeout, "開いている sessions パレットが子生成をライブ反映する")
    Support.waitForOutcomes(in: hub, atLeast: 2)

    // 別オーバーレイ差し替え時の didSet 解放（sessions → help、model → settingsPalette）。
    wc.showHelp()
    XCTAssertEqual(wc.model.overlay, .help)
    XCTAssertNil(wc.model.harnessSessionsPalette, "別オーバーレイ差し替えで sessions パレットを解放する")
    wc.dismissPalette()

    wc.showHarnessModelPalette(for: tab)
    XCTAssertNotNil(wc.model.harnessModelPalette)
    wc.showSettingsPalette()
    XCTAssertEqual(wc.model.overlay, .settingsPalette)
    XCTAssertNil(wc.model.harnessModelPalette, "別オーバーレイ差し替えで model パレットを解放する")
  }
}
