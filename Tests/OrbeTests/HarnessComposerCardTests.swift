import Foundation
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

@MainActor
final class HarnessComposerCardTests: OrbeTestCase {
  override func setUpWithError() throws {
    try super.setUpWithError()
    AppStatePersistence.save(
      AppStateFile(cachedShellPath: "/usr/bin:/bin", preferredLanguage: "ja"))
  }

  func testTurnDurationFormatCarriesRoundingIntoNextUnit() {
    let cases: [(Int, String)] = [
      (-5, "0.0s"),
      (14_240, "14.2s"),
      (59_949, "59.9s"),
      (59_950, "1m 0s"),
      (3_599_499, "59m 59s"),
      (3_599_500, "1h 0m"),
    ]
    for (ms, expected) in cases {
      XCTAssertEqual(
        HarnessStreamEntryMapper.formatTurnDuration(ms: ms), expected, "\(ms) ms の表記")
    }
  }

  func testTurnMetaAppearsOnlyForLandedCompletionWithRecordedMeta() {
    let meta = HarnessTurnMeta(
      kind: .claude, model: "claude-opus-4-6", effort: "high", durationMs: 14_240)
    let landed = HarnessStreamEntryMapper.mapOutcomeEntry(
      id: "o1", outcome: .completed(waits: [], reportedTo: nil, held: false, meta: meta))
    guard case .elements(let landedElements) = landed, landedElements.count == 1,
      case .piece(let landedPiece) = landedElements[0]
    else {
      return XCTFail("着地完了は 1 件の turnMeta piece を返す")
    }
    XCTAssertEqual(
      landedPiece.kind,
      .turnMeta(
        HarnessTurnMetaDisplay(
          modelPair: HarnessModelPairParts(model: "opus-4-6", cli: "claude", effort: "high"),
          modelOnly: nil, duration: "14.2s")))
    XCTAssertFalse(landedPiece.isTurnAnchor, "完了メタ行はターンジャンプの錨にしない")
    XCTAssertEqual(
      HarnessStreamEntryMapper.turnMetaDisplay(
        HarnessTurnMeta(kind: .codex, model: nil, durationMs: 900)),
      HarnessTurnMetaDisplay(
        modelPair: HarnessModelPairParts(model: nil, cli: "codex"), modelOnly: nil,
        duration: "0.9s"),
      "モデル未記録なら CLI と所要時間だけを出す")

    let waiting = HarnessStreamEntryMapper.mapOutcomeEntry(
      id: "o2",
      outcome: .completed(waits: [.child("s2")], reportedTo: nil, held: false, meta: meta))
    guard case .transparent = waiting else {
      return XCTFail("子待ちへ入る途中完了は作業区間を分断しない透過になる")
    }

    let noMeta = HarnessStreamEntryMapper.mapOutcomeEntry(
      id: "o3", outcome: .completed(waits: [], reportedTo: nil, held: false, meta: nil))
    guard case .elements(let noMetaElements) = noMeta, noMetaElements.isEmpty else {
      return XCTFail("メタ未記録の完了は空要素の区間境界になる")
    }

    let held = HarnessStreamEntryMapper.mapOutcomeEntry(
      id: "o4", outcome: .completed(waits: [], reportedTo: nil, held: true, meta: meta))
    guard case .elements(let heldElements) = held, heldElements.count == 1,
      case .piece(let heldPiece) = heldElements[0]
    else {
      return XCTFail("報告保留の完了は 1 件のログ行になる")
    }
    if case .turnMeta = heldPiece.kind {
      XCTFail("報告保留の完了には完了メタを出さない")
    }
  }

  func testUnavailableSwitchFromLiveStreamingClearsLiveCoarseFlags() throws {
    typealias Support = HarnessEngineTestSupport
    let hub = try Support.awaitMain { try await HarnessHub.start(Support.makeOptions()) }
    defer { Support.shutdown(hub) }
    let body = HarnessTabBody(
      conversationId: try XCTUnwrap(UUID(uuidString: hub.conversationId)),
      cwd: hub.cwd, hostView: HarnessTabHostView(), binding: .fresh())
    defer { body.detachForClose() }
    let stream = HarnessStreamModel(body: body)
    body.onChange = { [weak stream] change in
      MainActor.assumeIsolated { stream?.handleBodyChange(change) }
    }
    body.attachHub(hub)

    hub.submitHuman("!say 生成中の回答\n!hang")
    pumpMain(
      until: { stream.liveActivity.showsInline && stream.isDisplayedStreaming },
      timeout: Support.timeout,
      "生成中の回答でストリーム末尾進行中行と生成中キャレットが立つ")

    stream.updateNearBottom(false, in: stream.activeDisplayedSessionId)
    XCTAssertTrue(stream.showsComposerLiveStatus, "離脱時はコンポーザー上段 1 行が出る")

    body.binding = .unavailable(.corruptConversation)
    XCTAssertEqual(stream.liveActivity, .hidden)
    XCTAssertFalse(stream.liveActivity.showsInline, "表示不能への切替で進行中表示を畳む")
    XCTAssertFalse(stream.showsComposerLiveStatus, "表示不能への切替でコンポーザー上段 1 行を畳む")
    XCTAssertFalse(stream.isDisplayedStreaming, "表示不能への切替で生成中キャレットを消す")
  }

  func testInquiryArrivalCollapsesEmptyComposerButKeepsDraftOrCompositionExpanded() {
    let collapsing = Self.liveModel()
    collapsing.inquiries = [Self.permissionInquiry()]
    collapsing.syncRuntimeSnapshot()
    XCTAssertFalse(collapsing.showsComposerInput, "空の下書きで到着したら入力欄を畳む")
    collapsing.focusComposer()
    XCTAssertFalse(collapsing.showsComposerInput, "畳まれている状態から focusComposer だけでは展開しない")
    collapsing.inquiries = []
    collapsing.syncRuntimeSnapshot()
    XCTAssertTrue(collapsing.showsComposerInput, "全解消で入力欄を戻す")

    let drafting = Self.liveModel()
    drafting.composer.updateDraftFromUser("次の指示")
    drafting.inquiries = [Self.permissionInquiry()]
    drafting.syncRuntimeSnapshot()
    XCTAssertTrue(drafting.showsComposerInput, "下書き入力中の到着では展開を保つ")
    XCTAssertEqual(drafting.composer.draft, "次の指示")
    drafting.focusInquiryDock()
    XCTAssertTrue(drafting.showsComposerInput, "下書きがある間は確認カードへ移っても畳まない")
    drafting.composer.updateDraftFromUser("")
    drafting.focusInquiryDock()
    XCTAssertFalse(drafting.showsComposerInput, "空かつ非変換で離脱すると最小入力欄を畳む")
    drafting.inquiries = []
    drafting.syncRuntimeSnapshot()
    XCTAssertTrue(drafting.showsComposerInput, "全解消で入力欄を戻す")

    let composing = Self.liveModel()
    composing.composer.setComposing(true)
    composing.inquiries = [Self.permissionInquiry()]
    composing.syncRuntimeSnapshot()
    XCTAssertTrue(composing.showsComposerInput, "IME 変換中の到着では展開を保つ")
  }

  func testComposerCardViewHidesToolbarAndKeepsQueuedRowDuringInquiry() throws {
    enableSwiftUIAccessibility()
    let model = Self.liveModel()
    model.previewSource?.queuedHumanInputs = ["後続の指示"]
    model.syncRuntimeSnapshot()
    let queuedHeader = L10n.format(.harnessComposerQueuedHeader, .ja, 1)
    let policyLabel = L10n.string(HarnessApprovalPolicy.auto.labelKey, .ja)

    let window = OrbeWindowFake(
      contentRect: NSRect(x: 0, y: 0, width: 760, height: 480),
      styleMask: [.borderless], backing: .buffered, defer: false)
    let hosting = NSHostingView(
      rootView: HarnessComposerCardView(
        composer: model.composer, inquiryDock: model.inquiryDock, stream: model
      )
      .frame(width: 760)
      .environment(\.localization, LocalizationStore(language: .ja))
      .environment(\.chromeFontResolver, ChromeFontResolver()))
    window.contentView = hosting
    defer { window.contentView = nil }

    let normalNodes = try accessibilityNodes(in: window)
    let normalTexts = try accessibilityStaticTexts(in: window)
    XCTAssertNotNil(
      findButton(titled: policyLabel, in: normalNodes), "通常時はツールバーの承認ポリシーボタンを表示する")
    XCTAssertTrue(normalTexts.contains(queuedHeader), "通常時は予約入力行を表示する")
    XCTAssertNotNil(model.focusCoordinator.composerTextView?.window, "通常時は入力欄をマウントする")

    model.inquiries = [Self.permissionInquiry()]
    model.syncRuntimeSnapshot()
    let inquiryOnlyNodes = try accessibilityNodes(in: window)
    let inquiryOnlyTexts = try accessibilityStaticTexts(in: window)
    XCTAssertNil(
      findButton(titled: policyLabel, in: inquiryOnlyNodes), "確認待ち中はツールバーを表示しない")
    XCTAssertTrue(inquiryOnlyTexts.contains(queuedHeader), "入力欄が無くても予約入力行を表示する")
    XCTAssertNil(model.focusCoordinator.composerTextView?.window, "入力欄をマウントしない")

    model.inquiries = []
    model.syncRuntimeSnapshot()
    model.composer.updateDraftFromUser("/plan ")
    model.inquiries = [Self.permissionInquiry()]
    model.syncRuntimeSnapshot()
    let minimalInputNodes = try accessibilityNodes(in: window)
    let minimalInputTexts = try accessibilityStaticTexts(in: window)
    XCTAssertNil(
      findButton(titled: policyLabel, in: minimalInputNodes), "最小入力欄展開中もツールバーは表示しない")
    XCTAssertTrue(minimalInputTexts.contains(queuedHeader), "最小入力欄展開中は予約入力行を上に表示する")
    XCTAssertNotNil(model.focusCoordinator.composerTextView?.window, "最小入力欄展開中は入力欄をマウントする")
  }

  func testElapsedTimeFormat() {
    let start = Date(timeIntervalSinceReferenceDate: 0)
    XCTAssertEqual(HarnessElapsedTimeText.format(since: start, now: start), "0:00")
    XCTAssertEqual(
      HarnessElapsedTimeText.format(since: start, now: start.addingTimeInterval(14.9)), "0:14")
    XCTAssertEqual(
      HarnessElapsedTimeText.format(since: start, now: start.addingTimeInterval(3_725)), "1:02:05")
    XCTAssertEqual(
      HarnessElapsedTimeText.format(since: start, now: start.addingTimeInterval(-3)), "0:00")
  }

  func testSessionPresentationShortName() {
    let ja = LocalizationStore(language: .ja)
    let en = LocalizationStore(language: .en)
    XCTAssertEqual(
      HarnessSessionPresentation.shortName(
        id: "s1", isRoot: true, agent: "planner", localization: ja), "メイン")
    XCTAssertEqual(
      HarnessSessionPresentation.shortName(
        id: "s1", isRoot: true, agent: "planner", localization: en), "Main")
    XCTAssertEqual(
      HarnessSessionPresentation.shortName(
        id: "s2", isRoot: false, agent: "rev\u{202E}iewer", localization: ja), "reviewer")
    XCTAssertEqual(
      HarnessSessionPresentation.shortName(
        id: "s3", isRoot: false, agent: nil, localization: ja), "s3")
  }

  func testSubagentComposerPlaceholderPriority() throws {
    let ja = LocalizationStore(language: .ja)
    let sessions = [
      Self.rootSession(state: .working),
      HarnessStreamSessionSummary(
        id: "s2", seq: 2, kind: .codex, parentId: "s1", agent: "reviewer", agentSource: .user,
        model: "gpt-5.4", state: .done),
    ]
    let model = HarnessStreamModel.preview(
      screenMode: .stream(banner: nil), sessions: sessions, inspectedSessionId: "s2")
    model.configurePreviewInteraction(isLive: true, hasRunningTurn: true)

    let window = OrbeWindowFake(
      contentRect: NSRect(x: 0, y: 0, width: 760, height: 320),
      styleMask: [.borderless], backing: .buffered, defer: false)
    let hosting = NSHostingView(
      rootView: HarnessComposerCardView(
        composer: model.composer, inquiryDock: model.inquiryDock, stream: model
      )
      .frame(width: 760)
      .environment(\.localization, ja)
      .environment(\.chromeFontResolver, ChromeFontResolver()))
    window.contentView = hosting
    defer { window.contentView = nil }

    func currentPlaceholder() -> String? {
      flush(window)
      return model.focusCoordinator.composerTextView?.placeholder
    }

    pumpMain(
      until: {
        self.flush(window)
        return model.focusCoordinator.composerTextView != nil
      }, "入力欄がマウントされる")
    XCTAssertEqual(
      currentPlaceholder(), ja.string(.harnessComposerPlaceholderSubagent),
      "ライブ会話中の子閲覧時は他セッション稼働中でも「メイン会話へ送信…」を優先表示する")

    model.composer.updateDraftFromUser("確認後の指示")
    model.inquiries = [Self.permissionInquiry()]
    model.syncRuntimeSnapshot()
    XCTAssertEqual(
      currentPlaceholder(), ja.string(.harnessComposerPlaceholderSubagent),
      "確認待ち中の最小入力欄でも子閲覧時は「メイン会話へ送信…」を優先表示する")

    model.inspectSession(nil)
    XCTAssertEqual(
      currentPlaceholder(), ja.string(.harnessComposerPlaceholderQueued),
      "親閲覧へ戻ると稼働中は予約入力プレースホルダになる")

    model.configurePreviewInteraction(isLive: true, hasRunningTurn: false)
    XCTAssertEqual(
      currentPlaceholder(), ja.string(.harnessComposerPlaceholderLive),
      "確認待ちだけなら、送った文は予約にならないので通常プレースホルダになる")

    model.inquiries = []
    model.syncRuntimeSnapshot()
    model.inspectSession("s2")
    model.configurePreviewInteraction(isLive: false, hasRunningTurn: false)
    XCTAssertEqual(
      currentPlaceholder(), ja.string(.harnessComposerPlaceholderOffline),
      "非ライブの過去ログ閲覧時は子閲覧中でも「接続後に入力できます」を保つ")
  }

  private static func rootSession(state: HarnessSessionState) -> HarnessStreamSessionSummary {
    HarnessStreamSessionSummary(
      id: "s1", seq: 1, kind: .claude, parentId: nil, agent: nil, agentSource: nil,
      model: "claude-opus-4-6", state: state)
  }

  static func liveModel() -> HarnessStreamModel {
    let model = HarnessStreamModel.preview(
      screenMode: .stream(banner: nil), sessions: [rootSession(state: .working)])
    model.configurePreviewInteraction(isLive: true, hasRunningTurn: true)
    return model
  }

  static func permissionInquiry() -> HarnessInquiry {
    HarnessInquiry(
      id: "p1", sessionId: "s1",
      kind: .permission(
        HarnessPermissionInquiry(
          toolCallId: "tc1", title: "Run",
          options: [HarnessACPPermissionOption(optionId: "allow", name: "Allow", kind: .allowOnce)])
      ))
  }
}
