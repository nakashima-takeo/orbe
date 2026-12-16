import AppKit
import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 承認ポリシーパレット（`HarnessApprovalPolicyPaletteModel`）の固定 3 行・現在 `●` 初期選択・
/// 排他ブロック 4 種・同一ポリシー即閉鎖・実行時拒否の非閉鎖表示・成功閉鎖・
/// 閉鎖後の強参照サイクル不在（`PaletteModel` 解放）・次ターン反映案内行とアンカー保持、および
/// 実 `WindowController` 上でのライブ追従・離脱／非ライブ自動閉鎖・過去ログ／モーダル抑止を守る。
extension HarnessPalettesTests {
  /// 検索欄なし固定 3 行・現在値 `●` と初期選択・排他ブロック 4 種の個別理由＆無効化・
  /// 同一ポリシー即閉鎖・拒否時非閉鎖＋先頭エラー行＋アンカー保持＋無害化・成功閉鎖を守る。
  func testApprovalPolicyPaletteRowsBlockersSamePolicyRejectAndSuccess() {
    let palette = HarnessApprovalPolicyPaletteModel(
      workspaceId: UUID(), tabId: 1,
      snapshot: .init(kind: .claude, currentPolicy: .auto, blocker: nil),
      localization: LocalizationStore(language: .ja))

    XCTAssertFalse(palette.render.fieldVisible, "承認ポリシーパレットに検索欄は出さない")
    XCTAssertEqual(palette.render.rows.map(\.label), ["  確認あり", "● 自動判定", "  確認なし"])
    XCTAssertEqual(palette.render.selected, 1, "初期選択は現在ポリシー行に置く")

    var submitted: [HarnessApprovalPolicy] = []
    var dismissed = 0
    palette.onSubmitPolicy = { target in
      submitted.append(target)
      return target == .ask ? .rejected("切替\u{202E}拒否\n詳細") : .switched(target)
    }
    palette.onDismiss = { dismissed += 1 }

    // 排他ブロック 4 種はそれぞれ個別の理由を案内し、全行無効・減光で activate を抑止する。
    var captions: Set<String> = []
    for blocker in [
      HarnessApprovalPolicySwitchBlocker.closing, .switching, .modelSwitching, .notReady,
    ] {
      palette.update(snapshot: .init(kind: .claude, currentPolicy: .auto, blocker: blocker))
      XCTAssertFalse(palette.render.caption.isEmpty, "blocker \(blocker) の理由を案内する")
      captions.insert(palette.render.caption)
      XCTAssertTrue(palette.render.rows.allSatisfy { !$0.enabled && $0.dimmed })
      palette.activate()
    }
    XCTAssertEqual(captions.count, 4, "排他ブロック 4 種が個別の理由文言を表示する")
    XCTAssertTrue(submitted.isEmpty)
    XCTAssertEqual(dismissed, 0)

    // ブロック解除 → 現在と同一ポリシー確定は送信せず即閉鎖。
    palette.update(snapshot: .init(kind: .claude, currentPolicy: .auto, blocker: nil))
    palette.render.place(1)
    palette.activate()
    XCTAssertTrue(submitted.isEmpty, "同一ポリシー選択時は onSubmitPolicy を呼ばない")
    XCTAssertEqual(dismissed, 1)

    // 拒否時は閉じず先頭へ無害化済み failure 行を表示し、選択アンカー（.ask）を維持する。
    palette.render.place(0)
    palette.activate()
    pumpMain(until: { palette.lastError != nil }, "拒否エラーが反映される")
    XCTAssertEqual(dismissed, 1, "拒否時はパレットを閉じない")
    XCTAssertTrue(palette.render.rows[0].failure && !palette.render.rows[0].enabled)
    XCTAssertEqual(palette.render.rows[0].label, "切替拒否 詳細")
    XCTAssertEqual(palette.render.selected, 1, "エラー行挿入後も選択中ポリシー .ask のアンカーを維持する")

    // 成功時は onDismiss で閉じる（エラー行があるため .never は行 3）。
    palette.render.place(3)
    palette.activate()
    pumpMain(until: { dismissed == 2 }, "切替成功でパレットが閉じる")
    XCTAssertEqual(submitted, [.ask, .never])
  }

  /// `HarnessApprovalPolicyPaletteModel` は `render`（`PaletteModel`）と強参照サイクルを作らず、
  /// 所有参照の解放と同時にパレット本体と `PaletteModel` の両方が解放される（#10）。
  /// また `hasRunningNextTurnApprovalSession` 成立時は次ターン反映案内行を挿入しつつポリシー選択アンカーを保つ（#34）。
  func testApprovalPolicyPaletteReleasesWithoutRetainCycleAndShowsNextTurnNoticeRow() {
    weak var weakPalette: HarnessApprovalPolicyPaletteModel?
    weak var weakRender: PaletteModel?
    let loc = LocalizationStore(language: .ja)

    do {
      let palette = HarnessApprovalPolicyPaletteModel(
        workspaceId: UUID(), tabId: 1,
        snapshot: .init(
          kind: .codex, currentPolicy: .auto, blocker: nil,
          hasRunningNextTurnApprovalSession: true),
        localization: loc)
      weakPalette = palette
      weakRender = palette.render

      // 次ターン反映案内行（非活性・非エラー）が選択肢の下へ配置され、初期選択は現在ポリシー .auto（index 1）。
      XCTAssertEqual(palette.render.rows.count, 4)
      XCTAssertEqual(palette.render.rows.prefix(3).map(\.label), ["  確認あり", "● 自動判定", "  確認なし"])
      XCTAssertFalse(palette.render.rows[3].enabled)
      XCTAssertFalse(palette.render.rows[3].failure)
      XCTAssertEqual(
        palette.render.rows[3].label, loc.string(.harnessApprovalPaletteNextTurnNotice))
      XCTAssertEqual(palette.render.selected, 1, "案内行ではなく現在ポリシー行を初期選択する")

      // 案内行消滅（true → false）前後で 3 ポリシー選択肢の行添字（0, 1, 2）が一切ずれない。
      let policyRowsWithNotice = Array(palette.render.rows.prefix(3).map(\.label))
      palette.update(
        snapshot: .init(
          kind: .codex, currentPolicy: .auto, blocker: nil,
          hasRunningNextTurnApprovalSession: false))
      XCTAssertEqual(palette.render.rows.map(\.label), policyRowsWithNotice)
      XCTAssertEqual(palette.render.selected, 1)
      palette.update(
        snapshot: .init(
          kind: .codex, currentPolicy: .auto, blocker: nil,
          hasRunningNextTurnApprovalSession: true))
      XCTAssertEqual(palette.render.rows.prefix(3).map(\.label), policyRowsWithNotice)
      XCTAssertEqual(palette.render.rows.count, 4)

      // 案内行タップは無視され、エラー行挿入後も選択中ポリシー（.ask）アンカーを維持する。
      var submitted: [HarnessApprovalPolicy] = []
      palette.onSubmitPolicy = {
        submitted.append($0)
        return .switched($0)
      }
      palette.render.onTapRow(3)
      XCTAssertTrue(submitted.isEmpty)

      palette.render.place(0)  // .ask
      palette.setError("切替拒否")
      XCTAssertEqual(palette.render.rows.count, 5, "エラー行 + 3 ポリシー + 案内行の 5 行になる")
      XCTAssertTrue(palette.render.rows[0].failure)
      XCTAssertEqual(palette.render.rows[1...3].map(\.label), policyRowsWithNotice)
      XCTAssertEqual(
        palette.render.rows[4].label, loc.string(.harnessApprovalPaletteNextTurnNotice))
      XCTAssertEqual(palette.render.selected, 1, "エラー行挿入後も .ask アンカーを維持する")

      // エラー表示中に案内行が消えてもポリシー行添字（1, 2, 3）と .ask アンカー（index 1）が不変のまま保たれる。
      palette.update(
        snapshot: .init(
          kind: .codex, currentPolicy: .auto, blocker: nil,
          hasRunningNextTurnApprovalSession: false))
      XCTAssertEqual(palette.render.rows.count, 4)
      XCTAssertEqual(palette.render.rows[1...3].map(\.label), policyRowsWithNotice)
      XCTAssertEqual(palette.render.selected, 1, "案内行消去後も .ask アンカーを維持する")
    }

    XCTAssertNil(weakPalette, "閉鎖後に HarnessApprovalPolicyPaletteModel が解放される")
    XCTAssertNil(weakRender, "閉鎖後に PaletteModel（render）が強参照サイクルなく解放される")
  }

  /// 実 `WindowController` で承認ポリシーパレットのライブ追従・タブ／workspace／面切替自動閉鎖・
  /// 非ライブ化自動閉鎖・過去ログおよびモーダル抑止を守る。
  func testWindowControllerApprovalPolicyPaletteLiveSyncDetachedAndNonLiveDismiss() throws {
    let dirA = TestScratch.caseDir.appendingPathComponent("ap-ws-a", isDirectory: true)
    let dirB = TestScratch.caseDir.appendingPathComponent("ap-ws-b", isDirectory: true)
    try FileManager.default.createDirectory(at: dirA, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: dirB, withIntermediateDirectories: true)
    try JSONEncoder().encode(
      WorkspacesFile(
        version: WorkspacePersistence.version, activeWorkspace: 0,
        workspaces: [
          WorkspaceState(
            name: "wsA", rootPath: dirA.path, activeTab: 0, tabs: [.terminal(cwd: dirA.path)]),
          WorkspaceState(
            name: "wsB", rootPath: dirB.path, activeTab: 0, tabs: [.terminal(cwd: dirB.path)]),
        ])
    ).write(to: workspacesFile())

    let window = OrbeWindowFake()
    window.isKey = true
    let wc = WindowController(window: window)
    wc.browserView.reduceMotion = true
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }

    let opened = try XCTUnwrap(wc.openHarnessTab(workspaceIndex: 0, cwd: dirA.path, selects: true))
    let tab = try XCTUnwrap(wc.controlResolveTab(opened.tabId))
    let body = try XCTUnwrap(tab.harnessBody)
    let stream = try XCTUnwrap(body.hostView.streamModel)
    body.cancelResumeTask()
    let hub = try Support.awaitMain {
      try await wc.harnessHubRegistry.openNew(
        Support.makeOptions(
          conversationId: body.conversationId.uuidString, cwd: dirA.path,
          workspaceId: wc.current.id, workspaceRootPath: dirA.path,
          store: wc.harnessConversationStore))
    }
    body.attachHub(hub)

    try verifyApprovalPaletteWindowLifecycle(wc: wc, tab: tab, body: body, stream: stream, hub: hub)
  }

  private func verifyApprovalPaletteWindowLifecycle(
    wc: WindowController,
    tab: WorkspaceTab,
    body: HarnessTabBody,
    stream: HarnessStreamModel,
    hub: HarnessHub
  ) throws {
    // ステータス行アクションから開き、パレット選択で実ハブのポリシーを切り替える。
    stream.openApprovalPolicyPalette()
    XCTAssertEqual(wc.model.overlay, .harnessApprovalPolicyPalette)
    let palette = try XCTUnwrap(wc.model.harnessApprovalPolicyPalette)
    palette.render.place(2)  // .never
    palette.activate()
    pumpMain(
      until: { wc.model.overlay == .none && hub.approvalPolicy == .never },
      timeout: Support.timeout, "パレット確定で実ハブが .never へ切り替わり自動閉鎖する")
    XCTAssertEqual(stream.approvalPolicy, .never)

    // タブ切替・エディター面切替・workspace 切替で自動閉鎖・解放される（render も強参照サイクルなく解放）。
    wc.showHarnessApprovalPolicyPalette(for: tab)
    XCTAssertEqual(wc.model.overlay, .harnessApprovalPolicyPalette)
    weak var weakWindowRender: PaletteModel?
    weakWindowRender = wc.model.harnessApprovalPolicyPalette?.render
    XCTAssertNotNil(weakWindowRender)
    wc.select(.tab(wc.current.tabs[0]))
    XCTAssertEqual(wc.model.overlay, .none)
    XCTAssertNil(wc.model.harnessApprovalPolicyPalette)
    XCTAssertNil(weakWindowRender, "WindowController から閉じたパレットの PaletteModel も解放される")

    wc.select(.tab(tab))
    wc.showHarnessApprovalPolicyPalette(for: tab)
    wc.toggleEditorFace()
    XCTAssertEqual(wc.model.overlay, .none, "エディター面切替で自動閉鎖される")
    wc.toggleEditorFace()

    wc.showHarnessApprovalPolicyPalette(for: tab)
    wc.switchWorkspace(to: 1)
    XCTAssertEqual(wc.model.overlay, .none, "workspace 切替で自動閉鎖される")
    wc.switchWorkspace(to: 0)

    // モーダル表示中は開けない。
    wc.model.overlay = .languageSelect
    wc.showHarnessApprovalPolicyPalette(for: tab)
    XCTAssertEqual(wc.model.overlay, .languageSelect)
    wc.model.overlay = .none

    // 非ライブ化で自動閉鎖し、過去ログ閲覧中は開けない。
    wc.showHarnessApprovalPolicyPalette(for: tab)
    XCTAssertEqual(wc.model.overlay, .harnessApprovalPolicyPalette)
    body.binding = .failed("exited")
    XCTAssertEqual(wc.model.overlay, .none, "非ライブ化で自動閉鎖される")
    XCTAssertNil(wc.model.harnessApprovalPolicyPalette)

    let stamp = Date(timeIntervalSince1970: 1_000)
    body.applySavedConversation(
      HarnessSavedConversation(
        id: body.conversationId.uuidString, cwd: body.cwd, workspaceId: wc.current.id,
        workspaceRootPath: body.cwd, title: "過去", createdAt: stamp, updatedAt: stamp, closure: nil,
        approvalPolicy: .ask,
        sessions: [
          HarnessSavedSession(
            id: "s1", seq: 1, kind: .claude, parentId: nil, role: nil, roleSource: nil,
            model: "m1", agentSessionId: "a1", entries: [])
        ]))
    wc.showHarnessApprovalPolicyPalette(for: tab)
    XCTAssertEqual(wc.model.overlay, .none, "過去ログ閲覧時は承認ポリシーパレットを開かない")
  }
}
