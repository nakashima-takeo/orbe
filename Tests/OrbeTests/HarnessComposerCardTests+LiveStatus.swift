import AppKit
import SwiftUI
import XCTest

@testable import Orbe

extension HarnessComposerCardTests {
  private struct LivePresentationCase {
    let mode: HarnessStreamLiveActivity.Mode
    let expectedKey: L10nKey
    let expectedDetail: String?
    let expectedMono: Bool
  }

  /// `HarnessLiveStatusPresentation` が全稼働フェーズ・子待ち・裏稼働の表示要素を単一導出し、
  /// `showsComposerLiveStatus` がスクロール離脱・裏稼働・確認カード優先の契約に従うことを守る。
  func testLiveStatusPresentationAllPhasesAndComposerStatusEdgeContract() {
    let ja = LocalizationStore(language: .ja)
    let startedAt = Date(timeIntervalSinceReferenceDate: 100)
    let tool = HarnessLiveToolDetail(verb: "Bash", summary: "swift test")

    assertActiveLivePresentations(startedAt: startedAt, tool: tool, localization: ja)
    assertGroupAndBackgroundPresentations(startedAt: startedAt, tool: tool, localization: ja)
    assertComposerLiveStatusVisibilityContract()
  }

  private func assertActiveLivePresentations(
    startedAt: Date,
    tool: HarnessLiveToolDetail,
    localization ja: LocalizationStore
  ) {
    let cases: [LivePresentationCase] = [
      .init(
        mode: .active(phase: .connecting, tool: nil, thoughtExcerpt: nil, startedAt: startedAt),
        expectedKey: .harnessLivePhaseConnecting, expectedDetail: nil, expectedMono: false),
      .init(
        mode: .active(
          phase: .waitingResponse, tool: nil, thoughtExcerpt: nil, startedAt: startedAt),
        expectedKey: .harnessLivePhaseWaitingResponse, expectedDetail: nil, expectedMono: false),
      .init(
        mode: .active(phase: .thinking, tool: nil, thoughtExcerpt: "設計を確認", startedAt: startedAt),
        expectedKey: .harnessLivePhaseThinking, expectedDetail: "設計を確認", expectedMono: false),
      .init(
        mode: .active(phase: .thinking, tool: nil, thoughtExcerpt: "", startedAt: startedAt),
        expectedKey: .harnessLivePhaseThinking, expectedDetail: nil, expectedMono: false),
      .init(
        mode: .active(phase: .runningTool, tool: tool, thoughtExcerpt: nil, startedAt: startedAt),
        expectedKey: .harnessLivePhaseRunningTool, expectedDetail: "Bash · swift test",
        expectedMono: true),
      .init(
        mode: .active(phase: .streaming, tool: nil, thoughtExcerpt: nil, startedAt: startedAt),
        expectedKey: .harnessLivePhaseStreaming, expectedDetail: nil, expectedMono: false),
      .init(
        mode: .active(
          phase: .waitingRecovery, tool: nil, thoughtExcerpt: nil, startedAt: startedAt),
        expectedKey: .harnessLivePhaseWaitingRecovery, expectedDetail: nil, expectedMono: false),
    ]
    for item in cases {
      let activity = HarnessStreamLiveActivity(mode: item.mode, displayedPhase: .waitingResponse)
      let presentation = HarnessLiveStatusPresentation.make(from: activity, localization: ja)
      XCTAssertEqual(presentation?.phaseKey, item.expectedKey)
      XCTAssertEqual(presentation?.detail, item.expectedDetail)
      XCTAssertEqual(presentation?.detailIsMono, item.expectedMono)
      XCTAssertNil(presentation?.backgroundTarget)
    }
  }

  private func assertGroupAndBackgroundPresentations(
    startedAt: Date,
    tool: HarnessLiveToolDetail,
    localization ja: LocalizationStore
  ) {
    let chipRoot = HarnessLiveSessionChip(
      id: "s1", parentId: nil, role: nil, kind: .claude, model: nil, state: .working,
      phase: .streaming, tool: nil, turnStartedAt: startedAt, isConnected: true)
    let chipChild = HarnessLiveSessionChip(
      id: "s2", parentId: "s1", role: "reviewer", kind: .codex, model: nil, state: .working,
      phase: .runningTool, tool: tool, turnStartedAt: startedAt, isConnected: true)
    let waitingActivity = HarnessStreamLiveActivity(
      mode: .waitingChildren(children: [chipChild], startedAt: startedAt),
      displayedPhase: .waitingChild)
    let waiting = HarnessLiveStatusPresentation.make(from: waitingActivity, localization: ja)
    XCTAssertEqual(waiting?.phaseKey, .harnessLivePhaseWaitingChildren)
    XCTAssertEqual(waiting?.detail, "reviewer")
    XCTAssertNil(waiting?.backgroundTarget)

    let bgActivity = HarnessStreamLiveActivity(
      mode: .backgroundWorking(sessions: [chipRoot, chipChild], startedAt: startedAt),
      displayedPhase: .idle)
    let bg = HarnessLiveStatusPresentation.make(from: bgActivity, localization: ja)
    XCTAssertEqual(bg?.phaseKey, .harnessLivePhaseBackgroundWorking)
    XCTAssertEqual(bg?.detail, "メイン · reviewer")
    XCTAssertEqual(bg?.backgroundTarget, .init(id: "s1", isRoot: true, shortName: "メイン"))
    XCTAssertNil(HarnessLiveStatusPresentation.make(from: .hidden, localization: ja))
  }

  private func assertComposerLiveStatusVisibilityContract() {
    let model = Self.liveModel()
    XCTAssertTrue(model.liveActivity.showsInline)
    XCTAssertFalse(model.showsComposerLiveStatus, "スクロール未計測時はコンポーザー上段 1 行を出さない")
    model.updateNearBottom(true, in: "s1")
    XCTAssertFalse(model.showsComposerLiveStatus, "最下部閲覧中はコンポーザー上段 1 行を出さない")
    model.updateNearBottom(false, in: "s1")
    XCTAssertTrue(model.showsComposerLiveStatus, "稼働中の上スクロール離脱でコンポーザー上段 1 行が出る")
    model.inquiries = [Self.permissionInquiry()]
    model.syncRuntimeSnapshot()
    XCTAssertFalse(model.showsComposerLiveStatus, "確認カード展開中は常に非表示")
    model.inquiries = []
    model.syncRuntimeSnapshot()
    XCTAssertTrue(model.showsComposerLiveStatus, "確認カード解消後は離脱状態を反映して復帰する")
    model.updateNearBottom(true, in: "s1")
    XCTAssertFalse(model.showsComposerLiveStatus, "最下部復帰で消える")
  }

  /// 初回接続時に起動時フォールバックで退避先が決まったとき、ツールバーのモデル表示が退避先
  /// （`activeKind` / `activeModel`）を映し、接続解除で元の選択へ戻ることを守る。
  func testComposerToolbarDisplaysFallbackConnectingTargetDuringFreshConnect() throws {
    enableSwiftUIAccessibility()
    let env = HarnessDraftEnvironment(
      adapterStatuses: Dictionary(
        uniqueKeysWithValues: HarnessAgentKind.allCases.map {
          ($0, DesignSceneFixtures.harnessAdapterStatus($0, available: true))
        }))
    let draft = HarnessDraftConfig(kind: .claude, model: "claude-opus-4-7")
    let fallbackTarget = HarnessConnectTarget(kind: .codex, model: "gpt-5.4")
    let connectingModel = HarnessStreamModel.preview(
      screenMode: .stream(banner: nil),
      fresh: .init(
        presentation: HarnessDraftPresentation(
          draft: draft, environment: env, connectingTarget: fallbackTarget),
        isConnecting: true,
        pendingFirstInput: "開始してください"))

    let window = OrbeWindowFake(
      contentRect: NSRect(x: 0, y: 0, width: 760, height: 260),
      styleMask: [.borderless], backing: .buffered, defer: false)
    let hosting = NSHostingView(
      rootView: HarnessComposerCardView(
        composer: connectingModel.composer, inquiryDock: connectingModel.inquiryDock,
        stream: connectingModel
      )
      .frame(width: 760)
      .environment(\.localization, LocalizationStore(language: .ja))
      .environment(\.chromeFontResolver, ChromeFontResolver()))
    window.contentView = hosting
    defer { window.contentView = nil }

    let nodes = try accessibilityNodes(in: window)
    XCTAssertNotNil(
      findButton(titled: "gpt-5.4 (codex)", in: nodes),
      "初回接続フォールバック退避中はツールバーへ退避先 CLI とモデル名を表示する")

    connectingModel.draftPresentation = HarnessDraftPresentation(
      draft: draft, environment: env, connectingTarget: nil)
    let revertedNodes = try accessibilityNodes(in: window)
    XCTAssertNotNil(
      findButton(titled: "opus-4-7 (claude)", in: revertedNodes),
      "接続解除で元のドラフト選択表記へ戻る")
  }
}
