import AppKit
import Foundation
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

extension HarnessPalettesTests {
  func testApprovalPolicyPaletteRowsBlockersSamePolicyRejectAndSuccess() {
    let loc = LocalizationStore(language: .ja)
    XCTAssertEqual(
      HarnessApprovalPolicy.allCases.map { loc.string($0.labelKey) }, ["Ask", "Auto", "Allow all"])
    let enLoc = LocalizationStore(language: .en)
    XCTAssertEqual(
      HarnessApprovalPolicy.allCases.map { enLoc.string($0.labelKey) },
      ["Ask", "Auto", "Allow all"])

    let stub = HarnessApprovalPolicyTargetStub(currentPolicy: .auto)
    let palette = stub.makePalette()
    XCTAssertEqual(palette.selectedPolicy, .auto, "初期選択は現在ポリシーに置く")
    XCTAssertNil(palette.statusBand)
    var dismissed = 0
    palette.onDismiss = { dismissed += 1 }

    var captions: Set<String> = []
    for blocker in [
      HarnessApprovalPolicySwitchBlocker.closing, .switching, .modelSwitching, .effortChanging,
      .notReady,
    ] {
      stub.setBlocker(blocker)
      palette.sync()
      guard case .blocked(let caption) = palette.statusBand else {
        return XCTFail("blocker \(blocker) の理由を状態帯へ出す")
      }
      captions.insert(caption)
      XCTAssertFalse(palette.isEnabled)
      XCTAssertNil(palette.selectedPolicy, "切替不可の間は選択を置かない")
      palette.tap(.ask)
    }
    XCTAssertEqual(captions.count, 5, "排他ブロックの種別ごとに異なる理由文言を表示する")
    XCTAssertTrue(stub.applied.isEmpty)
    XCTAssertEqual(dismissed, 0)

    stub.setBlocker(nil)
    palette.sync()
    XCTAssertEqual(palette.selectedPolicy, .auto, "ブロック解除で現在ポリシーの選択へ戻る")
    palette.activate()
    XCTAssertTrue(stub.applied.isEmpty, "同一ポリシー選択時は切替を呼ばない")
    XCTAssertEqual(dismissed, 1)

    stub.results = [.rejected("切替\u{202E}拒否\n詳細")]
    palette.tap(.ask)
    XCTAssertEqual(palette.statusBand, .submitting(loc.string(.harnessApprovalBlockerSwitching)))
    pumpMain(until: { palette.lastError != nil }, "拒否エラーが反映される")
    XCTAssertEqual(dismissed, 1, "拒否時はポップオーバーを閉じない")
    XCTAssertEqual(palette.statusBand, .failure("切替拒否 詳細"))
    XCTAssertEqual(palette.selectedPolicy, .ask, "拒否後も選択中ポリシーを保つ")

    palette.jump(1)
    XCTAssertEqual(palette.selectedPolicy, .never)
    palette.activate()
    pumpMain(until: { dismissed == 2 }, "切替成功でポップオーバーが閉じる")
    XCTAssertEqual(stub.applied, [.ask, .never])
  }

  func testApprovalPolicyPaletteReleasesWithoutRetainCycleAndTracksNextTurnNotice() {
    weak var weakPalette: HarnessApprovalPolicyPaletteModel?
    let stub = HarnessApprovalPolicyTargetStub(
      currentPolicy: .auto, hasRunningNextTurnApprovalSession: true)
    do {
      let palette = stub.makePalette()
      weakPalette = palette
      XCTAssertEqual(palette.state.hasRunningNextTurnApprovalSession, true)
      palette.modality = .pointer
      palette.hover(.ask)
      XCTAssertEqual(palette.selectedPolicy, .ask)
      stub.state = HarnessApprovalPolicyTargetState(
        kind: .claude, currentPolicy: .auto, blocker: nil,
        hasRunningNextTurnApprovalSession: false)
      palette.sync()
      XCTAssertEqual(palette.state.hasRunningNextTurnApprovalSession, false, "案内の有無へ追従する")
      XCTAssertEqual(palette.selectedPolicy, .ask, "案内の有無が変わっても選択を保つ")

      stub.state = nil
      var dismissed = false
      palette.onDismiss = { dismissed = true }
      palette.sync()
      XCTAssertTrue(dismissed, "対象が消えたら閉じる")
    }
    XCTAssertNil(weakPalette, "閉鎖後に HarnessApprovalPolicyPaletteModel が解放される")
  }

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
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
    }

    let opened = try XCTUnwrap(
      wc.session.openHarnessTab(workspaceIndex: 0, cwd: dirA.path, selects: true))
    let tab = try XCTUnwrap(wc.session.controlResolveTab(opened.tabId))
    let body = try XCTUnwrap(tab.harnessBody)
    let stream = try XCTUnwrap(wc.harnessHost(of: body)?.streamModel)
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
    stream.openApprovalPolicyPalette()
    XCTAssertEqual(wc.model.overlay, .harnessApprovalPolicyPalette)
    let palette = try XCTUnwrap(wc.model.harnessApprovalPolicyPalette)
    palette.tap(.never)
    pumpMain(
      until: { wc.model.overlay == .none && hub.approvalPolicy == .never },
      timeout: Support.timeout, "確定で実ハブが .never へ切り替わり自動閉鎖する")
    XCTAssertEqual(stream.approvalPolicy, .never)

    wc.showHarnessApprovalPolicyPalette(for: tab)
    XCTAssertEqual(wc.model.overlay, .harnessApprovalPolicyPalette)
    XCTAssertEqual(stream.activePopoverKind, .approvalPolicy, "開いている間はツールバーのボタンを開状態にする")
    weak var weakWindowPalette: HarnessApprovalPolicyPaletteModel?
    weakWindowPalette = wc.model.harnessApprovalPolicyPalette
    XCTAssertNotNil(weakWindowPalette)
    wc.session.select(.tab(wc.current.tabs[0]))
    XCTAssertEqual(wc.model.overlay, .none)
    XCTAssertNil(wc.model.harnessApprovalPolicyPalette)
    XCTAssertNil(weakWindowPalette, "WindowController から閉じたポップオーバーが解放される")
    XCTAssertNil(stream.activePopoverKind)

    wc.session.select(.tab(tab))
    wc.showHarnessApprovalPolicyPalette(for: tab)
    wc.toggleEditorFace()
    XCTAssertEqual(wc.model.overlay, .none, "エディター面切替で自動閉鎖される")
    wc.toggleEditorFace()

    wc.showHarnessApprovalPolicyPalette(for: tab)
    wc.session.switchWorkspace(to: 1)
    XCTAssertEqual(wc.model.overlay, .none, "workspace 切替で自動閉鎖される")
    wc.session.switchWorkspace(to: 0)

    wc.model.overlay = .languageSelect
    wc.showHarnessApprovalPolicyPalette(for: tab)
    XCTAssertEqual(wc.model.overlay, .languageSelect)
    wc.model.overlay = .none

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
            id: "s1", seq: 1, kind: .claude, parentId: nil, agent: nil, agentSource: nil,
            model: "m1", agentSessionId: "a1", entries: [])
        ]))
    wc.showHarnessApprovalPolicyPalette(for: tab)
    XCTAssertEqual(wc.model.overlay, .none, "過去ログ閲覧時は承認ポリシーポップオーバーを開かない")
  }

  func testApprovalPolicyCardStaysWithinMaxHeight() {
    let palette = DesignSceneFixtures.harnessApprovalPolicyPopoverModel(
      blocker: .switching, hasRunningNextTurnApprovalSession: true)
    func mountCard(maxHeight: CGFloat) -> NSHostingView<some View> {
      let hosting = NSHostingView(
        rootView: HarnessApprovalPolicyPopoverCard(model: palette, maxHeight: maxHeight)
          .frame(width: 320)
          .environment(\.localization, LocalizationStore(language: .ja)))
      _ = host(hosting, size: NSSize(width: 340, height: 1_000))
      return hosting
    }

    let natural = mountCard(maxHeight: 1_000)
    pumpMain(until: { natural.fittingSize.height > 150 }, "状態帯・3 行・案内がすべて載る")
    let naturalHeight = natural.fittingSize.height
    XCTAssertLessThan(naturalHeight, 1_000)

    let limit = naturalHeight - 80
    let clamped = mountCard(maxHeight: limit)
    pumpMain(until: { clamped.fittingSize.height > limit - 1 }, "残りの高さいっぱいまで一覧を出す")
    XCTAssertLessThanOrEqual(clamped.fittingSize.height, limit + 0.5, "最大の高さを超えない")
  }
}
