import AppKit
import Observation
import SwiftUI
import XCTest

@testable import Orbe

extension HarnessComposerCardTests {
  /// `HarnessLiveStatusPresentation` の表示導出規則（ツール等幅要約・`tool == nil`・思考抜粋有無・
  /// 子待ち/裏稼働の名前連結と空配列・`backgroundTarget` の 28 字無害化上限・`.hidden`）と、
  /// `showsComposerLiveStatus` のエッジ契約（離脱・裏稼働常時・`.hidden`・確認カード排他・
  /// 非アクティブセッション隔離・セッション切替再同期）を守る。
  func testLiveStatusPresentationAndComposerLiveStatusEdgeContract() {
    let ja = LocalizationStore(language: .ja)
    let startedAt = Date(timeIntervalSinceReferenceDate: 100)
    let tool = HarnessLiveToolDetail(verb: "Bash", summary: "swift test")

    assertActiveLivePresentationRules(startedAt: startedAt, tool: tool, localization: ja)
    assertGroupAndBackgroundPresentationRules(startedAt: startedAt, localization: ja)
    assertComposerLiveStatusVisibilityContract()
  }

  private func assertActiveLivePresentationRules(
    startedAt: Date,
    tool: HarnessLiveToolDetail,
    localization ja: LocalizationStore
  ) {
    let runningTool = HarnessLiveStatusPresentation.make(
      from: .init(
        mode: .active(phase: .runningTool, tool: tool, thoughtExcerpt: "無視", startedAt: startedAt),
        displayedPhase: .runningTool),
      localization: ja)
    XCTAssertEqual(runningTool?.phaseKey, .harnessLivePhaseRunningTool)
    XCTAssertEqual(runningTool?.detail, "Bash · swift test")
    XCTAssertEqual(runningTool?.detailIsMono, true)
    XCTAssertNil(runningTool?.backgroundTarget)

    let runningToolNil = HarnessLiveStatusPresentation.make(
      from: .init(
        mode: .active(phase: .runningTool, tool: nil, thoughtExcerpt: nil, startedAt: startedAt),
        displayedPhase: .runningTool),
      localization: ja)
    XCTAssertEqual(runningToolNil?.phaseKey, .harnessLivePhaseRunningTool)
    XCTAssertNil(runningToolNil?.detail)
    XCTAssertEqual(runningToolNil?.detailIsMono, true)

    let thinking = HarnessLiveStatusPresentation.make(
      from: .init(
        mode: .active(phase: .thinking, tool: nil, thoughtExcerpt: "設計を確認", startedAt: startedAt),
        displayedPhase: .thinking),
      localization: ja)
    XCTAssertEqual(thinking?.phaseKey, .harnessLivePhaseThinking)
    XCTAssertEqual(thinking?.detail, "設計を確認")
    XCTAssertEqual(thinking?.detailIsMono, false)

    let thinkingEmpty = HarnessLiveStatusPresentation.make(
      from: .init(
        mode: .active(phase: .thinking, tool: nil, thoughtExcerpt: "", startedAt: startedAt),
        displayedPhase: .thinking),
      localization: ja)
    XCTAssertNil(thinkingEmpty?.detail)

    let noDetailPhases: [(HarnessLivePhase, L10nKey)] = [
      (.connecting, .harnessLivePhaseConnecting),
      (.waitingResponse, .harnessLivePhaseWaitingResponse),
      (.streaming, .harnessLivePhaseStreaming),
      (.waitingChild, .harnessLivePhaseWaitingChildren),
      (.waitingRecovery, .harnessLivePhaseWaitingRecovery),
    ]
    for (phase, expectedKey) in noDetailPhases {
      let presentation = HarnessLiveStatusPresentation.make(
        from: .init(
          mode: .active(phase: phase, tool: tool, thoughtExcerpt: "残骸", startedAt: startedAt),
          displayedPhase: phase),
        localization: ja)
      XCTAssertEqual(presentation?.phaseKey, expectedKey)
      XCTAssertNil(presentation?.detail, "\(phase) は詳細を出さない")
      XCTAssertEqual(presentation?.detailIsMono, false)
      XCTAssertNil(presentation?.backgroundTarget)
    }
  }

  private func assertGroupAndBackgroundPresentationRules(
    startedAt: Date,
    localization ja: LocalizationStore
  ) {
    let chipRoot = HarnessLiveSessionRef(id: "s1", isRoot: true, role: nil)
    let longDirtyRole = "\u{1B}[31m" + String(repeating: "あ", count: 35) + "\u{202E}"
    let chipLongChild = HarnessLiveSessionRef(id: "s2", isRoot: false, role: longDirtyRole)
    let chipRoleless = HarnessLiveSessionRef(id: "s3", isRoot: false, role: nil)
    let chipCoder = HarnessLiveSessionRef(id: "s4", isRoot: false, role: "coder")

    let emptyWaiting = HarnessLiveStatusPresentation.make(
      from: .init(
        mode: .waitingChildren(children: [], startedAt: startedAt), displayedPhase: .waitingChild),
      localization: ja)
    XCTAssertEqual(emptyWaiting?.phaseKey, .harnessLivePhaseWaitingChildren)
    XCTAssertNil(emptyWaiting?.detail)
    XCTAssertNil(emptyWaiting?.backgroundTarget)

    let multiWaiting = HarnessLiveStatusPresentation.make(
      from: .init(
        mode: .waitingChildren(
          children: [chipRoot, chipRoleless, chipCoder], startedAt: startedAt),
        displayedPhase: .waitingChild),
      localization: ja)
    XCTAssertEqual(multiWaiting?.phaseKey, .harnessLivePhaseWaitingChildren)
    XCTAssertEqual(multiWaiting?.detail, "メイン · s3 · coder")
    XCTAssertEqual(multiWaiting?.detailIsMono, false)
    XCTAssertEqual(multiWaiting?.startedAt, startedAt)
    XCTAssertNil(multiWaiting?.backgroundTarget)

    let emptyBg = HarnessLiveStatusPresentation.make(
      from: .init(
        mode: .backgroundWorking(sessions: [], startedAt: startedAt), displayedPhase: .idle),
      localization: ja)
    XCTAssertEqual(emptyBg?.phaseKey, .harnessLivePhaseBackgroundWorking)
    XCTAssertNil(emptyBg?.detail)
    XCTAssertNil(emptyBg?.backgroundTarget)

    let bgLongFirst = HarnessLiveStatusPresentation.make(
      from: .init(
        mode: .backgroundWorking(sessions: [chipLongChild, chipRoot], startedAt: startedAt),
        displayedPhase: .idle),
      localization: ja)
    let expectedShortName = String(repeating: "あ", count: 28)
    XCTAssertEqual(bgLongFirst?.phaseKey, .harnessLivePhaseBackgroundWorking)
    XCTAssertEqual(bgLongFirst?.backgroundTarget?.id, "s2")
    XCTAssertEqual(bgLongFirst?.backgroundTarget?.isRoot, false)
    XCTAssertEqual(
      bgLongFirst?.backgroundTarget?.shortName, expectedShortName,
      "遷移ボタン短縮名は ANSI/Bidi 除去かつ 28 スカラ上限へ厳密に収める")
    XCTAssertEqual(
      bgLongFirst?.detail, "\(String(repeating: "あ", count: 35)) · メイン",
      "裏稼働の詳細は無害化済みセッション短縮名を中黒で連結する")
    XCTAssertEqual(bgLongFirst?.detailIsMono, false)
    XCTAssertNil(HarnessLiveStatusPresentation.make(from: .hidden, localization: ja))
  }

  private func assertComposerLiveStatusVisibilityContract() {
    let workingRoot = HarnessStreamSessionSummary(
      id: "s1", seq: 1, kind: .claude, parentId: nil, role: nil, roleSource: nil,
      model: "claude-opus-4-6", state: .working, isConnected: true)
    let idleChild = HarnessStreamSessionSummary(
      id: "s2", seq: 2, kind: .codex, parentId: "s1", role: "reviewer", roleSource: .user,
      model: "gpt-5.4", state: .done, isConnected: false)
    let model = HarnessStreamModel.preview(
      screenMode: .stream(banner: nil), sessions: [workingRoot, idleChild],
      entriesBySession: ["s1": [], "s2": []])
    model.configurePreviewInteraction(isLive: true, hasRunningTurn: true)

    XCTAssertTrue(model.liveActivity.showsInline)
    XCTAssertFalse(model.showsComposerLiveStatus, "スクロール未計測時はコンポーザー上段 1 行を出さない")
    model.updateNearBottom(false, in: "s2")
    XCTAssertFalse(model.showsComposerLiveStatus, "非アクティブセッションの離脱通知は表示中セッションへ影響しない")
    model.updateNearBottom(true, in: "s1")
    XCTAssertFalse(model.showsComposerLiveStatus, "最下部閲覧中はコンポーザー上段 1 行を出さない")
    // 下端ピン有効のまま確認カードでスクロール領域が縮小し isNearBottom == false になっていた場合、
    // 確認カード解消時は非アニメーション下端追従前に古い false をリセットして途中 1 フレームもチラつかせない。
    model.updateNearBottom(false, in: "s1")
    model.inquiries = [Self.permissionInquiry()]
    model.syncRuntimeSnapshot()
    XCTAssertFalse(model.showsComposerLiveStatus, "確認カード展開中は常に非表示")
    let flippedDuringResolve = LockedBox(false)
    withObservationTracking {
      _ = model.showsComposerLiveStatus
    } onChange: {
      flippedDuringResolve.set(true)
    }
    model.inquiries = []
    model.syncRuntimeSnapshot()
    XCTAssertFalse(flippedDuringResolve.get(), "下端ピン有効時の確認カード解消で途中 1 フレームも true にしない")
    XCTAssertFalse(model.showsComposerLiveStatus, "下端ピン有効時の確認カード解消で一瞬チラつかせない")
    XCTAssertEqual(
      model.sessionStates["s1"]?.scrollRequest?.targetId, HarnessSessionStreamView.bottomAnchorId)

    // 手動離脱（isPinnedToBottom == false）中に確認カードが挟まった場合は、解消後に離脱表示へ復帰する。
    model.updateBottomPin(false, in: "s1")
    model.updateNearBottom(false, in: "s1")
    XCTAssertTrue(model.showsComposerLiveStatus, "稼働中の上スクロール離脱でコンポーザー上段 1 行が出る")
    model.inquiries = [Self.permissionInquiry()]
    model.syncRuntimeSnapshot()
    XCTAssertFalse(model.showsComposerLiveStatus, "確認カード展開中は常に非表示")
    model.inquiries = []
    model.syncRuntimeSnapshot()
    XCTAssertTrue(model.showsComposerLiveStatus, "確認カード解消後は手動離脱状態を反映して復帰する")
    model.updateNearBottom(true, in: "s1")
    XCTAssertFalse(model.showsComposerLiveStatus, "最下部復帰で消える")

    assertBackgroundAndHiddenLiveStatusVisibility(on: model)
  }

  private func assertBackgroundAndHiddenLiveStatusVisibility(on model: HarnessStreamModel) {
    // 非稼働子 s2 を閲覧中に親 s1 が裏稼働: スクロール位置（未計測/最下部/離脱）を問わず常時表示、確認カード展開中のみ非表示。
    model.inspectSession("s2")
    XCTAssertTrue(model.liveActivity.isBackgroundWorking)
    XCTAssertTrue(model.showsComposerLiveStatus, "裏稼働はスクロール未計測でもコンポーザー上段へ常時表示")
    model.updateNearBottom(true, in: "s2")
    XCTAssertTrue(model.showsComposerLiveStatus, "裏稼働は最下部閲覧中でも表示を保つ")
    model.updateNearBottom(false, in: "s2")
    XCTAssertTrue(model.showsComposerLiveStatus, "裏稼働は離脱中でも表示を保つ")
    model.inquiries = [Self.permissionInquiry()]
    model.syncRuntimeSnapshot()
    XCTAssertFalse(model.showsComposerLiveStatus, "裏稼働中でも確認カード展開中は常に非表示")
    model.inquiries = []
    model.syncRuntimeSnapshot()
    XCTAssertTrue(model.showsComposerLiveStatus)

    // 稼働中親 s1 へ戻すと未計測リセットによりコンポーザー上段は消える。
    model.inspectSession(nil)
    XCTAssertTrue(model.liveActivity.showsInline)
    XCTAssertFalse(model.showsComposerLiveStatus, "セッション切替で新しい表示中セッションの条件へ再同期する")

    // .hidden 時は離脱中でもコンポーザー上段を出さない。
    model.applyLiveActivity(.hidden, allowsAutoScrollOnAppear: false)
    model.updateNearBottom(false, in: "s1")
    XCTAssertFalse(model.showsComposerLiveStatus, ".hidden 時は離脱していても非表示")
  }

  /// 実 `HarnessComposerCardView` 上の上段進行中 1 行が、離脱時は `最新へ` ボタンで `jumpToBottom()` を、
  /// 裏稼働時は `<短縮名>へ` ボタンで該当セッション切替（親は `nil`・子は ID）を実行し、
  /// 確認カード展開中は上段から消えて排他切替することを守る。
  func testComposerLiveStatusViewButtonsJumpToBottomSwitchSessionAndYieldToInquiry() throws {
    enableSwiftUIAccessibility()
    let model = HarnessStreamModel.preview(
      screenMode: .stream(banner: nil),
      sessions: [
        Self.summary(id: "s1", kind: .claude, state: .working),
        Self.summary(id: "s2", kind: .codex, role: "reviewer", state: .done, isConnected: false),
      ],
      entriesBySession: ["s1": [], "s2": []],
      previewNow: Date(timeIntervalSince1970: 1_700_000_042))
    model.configurePreviewInteraction(isLive: true, hasRunningTurn: true)

    let window = mountComposerCardWindow(model: model, height: 320)
    defer { window.contentView = nil }

    let latestLabel = L10n.string(.harnessLiveJumpLatest, .ja)
    XCTAssertNil(findButton(titled: latestLabel, in: try accessibilityNodes(in: window)))
    model.updateBottomPin(false, in: "s1")
    model.updateNearBottom(false, in: "s1")
    let latestButton = try XCTUnwrap(
      findButton(titled: latestLabel, in: try accessibilityNodes(in: window)),
      "稼働中の離脱時は上段 1 行に『最新へ』ボタンが現れる")
    XCTAssertTrue(latestButton.performPress())
    let jumpReq = try XCTUnwrap(model.sessionStates["s1"]?.scrollRequest)
    XCTAssertEqual(jumpReq.targetId, HarnessSessionStreamView.bottomAnchorId)
    XCTAssertTrue(jumpReq.animated)
    XCTAssertTrue(model.scrollTracker(for: "s1").isPinnedToBottom)

    model.inquiries = [Self.permissionInquiry()]
    model.syncRuntimeSnapshot()
    XCTAssertNil(
      findButton(titled: latestLabel, in: try accessibilityNodes(in: window)),
      "確認カード展開中は進行中 1 行を表示しない")
    model.inquiries = []
    model.syncRuntimeSnapshot()

    model.inspectSession("s2")
    let mainJumpLabel = L10n.format(.harnessLiveJumpSession, .ja, "メイン")
    let mainButton = try XCTUnwrap(
      findButton(titled: mainJumpLabel, in: try accessibilityNodes(in: window)),
      "親の裏稼働時は『メインへ』ボタンが現れる")
    XCTAssertTrue(mainButton.performPress())
    XCTAssertEqual(model.activeDisplayedSessionId, "s1")
    XCTAssertNil(model.inspectedSessionId)

    let switchedSessions = [
      Self.summary(id: "s1", kind: .claude, state: .idle),
      Self.summary(id: "s2", kind: .codex, role: "reviewer", state: .working),
    ]
    model.previewSource = HarnessStreamModel.PreviewSource(
      screenMode: .stream(banner: nil), cwd: "/Users/demo/orbe", sessions: switchedSessions,
      entriesBySession: ["s1": [], "s2": []], pendingBySession: [:],
      activeGroupsByParent: [:], inquiries: [], waitsBySession: [:])
    model.sessions = switchedSessions
    model.syncRuntimeSnapshot()
    let childJumpLabel = L10n.format(.harnessLiveJumpSession, .ja, "reviewer")
    let childButton = try XCTUnwrap(
      findButton(titled: childJumpLabel, in: try accessibilityNodes(in: window)),
      "子の裏稼働時は『<役割名>へ』ボタンが現れる")
    XCTAssertTrue(childButton.performPress())
    XCTAssertEqual(model.activeDisplayedSessionId, "s2")
    XCTAssertEqual(model.inspectedSessionId, "s2")
  }

  private func mountComposerCardWindow(
    model: HarnessStreamModel, height: CGFloat
  ) -> OrbeWindowFake {
    let window = OrbeWindowFake(
      contentRect: NSRect(x: 0, y: 0, width: 760, height: height),
      styleMask: [.borderless], backing: .buffered, defer: false)
    let hosting = NSHostingView(
      rootView: HarnessComposerCardView(
        composer: model.composer, inquiryDock: model.inquiryDock, stream: model
      )
      .frame(width: 760)
      .environment(\.localization, LocalizationStore(language: .ja))
      .environment(\.chromeFontResolver, ChromeFontResolver()))
    window.contentView = hosting
    return window
  }

  private static func summary(
    id: String,
    kind: HarnessAgentKind,
    role: String? = nil,
    state: HarnessSessionState,
    isConnected: Bool = true
  ) -> HarnessStreamSessionSummary {
    HarnessStreamSessionSummary(
      id: id, seq: Int(id.dropFirst()) ?? 1, kind: kind, parentId: role == nil ? nil : "s1",
      role: role, roleSource: role == nil ? nil : .user,
      model: kind == .claude ? "claude-opus-4-6" : "gpt-5.4",
      state: state, isConnected: isConnected)
  }

  /// 初回接続時に起動時フォールバックで退避先が決まったとき、ツールバーのモデル表示が退避先
  /// （`activeKind` / `activeModel`、モデル未設定時は CLI 名）を映し、接続解除で元の選択へ戻ることを守る。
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
      draft: draft, environment: env, connectingTarget: HarnessConnectTarget(kind: .agy, model: nil)
    )
    let unsetAgy = HarnessModelPairParts.modelPair(
      kind: .agy, model: nil, unsetLabel: L10n.string(.harnessStatusModelUnset, .ja)
    ).plainText
    XCTAssertNotNil(
      findButton(titled: unsetAgy, in: try accessibilityNodes(in: window)),
      "退避先モデル未設定（CLI 既定）時はツールバーへ退避先 CLI と未設定表記を表示する")

    connectingModel.draftPresentation = HarnessDraftPresentation(
      draft: draft, environment: env, connectingTarget: nil)
    let revertedNodes = try accessibilityNodes(in: window)
    XCTAssertNotNil(
      findButton(titled: "opus-4-7 (claude)", in: revertedNodes),
      "接続解除で元のドラフト選択表記へ戻る")
  }
}
