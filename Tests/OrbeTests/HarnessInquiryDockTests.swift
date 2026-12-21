import AppKit
import Foundation
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

/// 確認・許可ドック（`HarnessInquiryDockModel` と `HarnessStreamModel` 結線）の誤確定防止
/// （問タブ初回表示時初期選択・未閲覧保護・統一 350ms ガード・リピート抑止）、質問型の単一/複数選択・
/// 常設「その他」・空 `options`・複数問未回答ジャンプ、許可型の `options` 順序・`optionId` 完全一致・
/// キー確定とクリック送信・エラー表示、および複数問い合わせの ID 錨・下書き辞書保持＆掃除・発信元セッション切替を守る。
///
/// 壊れると何が起きるか。`⌘⌘` ジャンプ直後の誤打で意図しない権限許可や未完了の質問回答が送信される。
/// 複数選択の回答順が崩れたり空 `options` の問に回答できなくなったりする。バックグラウンドの問い合わせ増減で
/// 編集中の下書きが消失し、別セッションからの問い合わせ元へ遷移できなくなる。
@MainActor
final class HarnessInquiryDockTests: OrbeTestCase {
  typealias Support = HarnessEngineTestSupport

  override func setUpWithError() throws {
    try super.setUpWithError()
    AppStatePersistence.save(
      AppStateFile(cachedShellPath: "/usr/bin:/bin", preferredLanguage: "ja"))
  }

  /// 質問型で初回表示時初期選択・未閲覧保護・350ms ガード・リピート抑止・単一/複数選択フォーマット
  /// （定義順＋「その他」`", "` 連結）・空 `options` 非自動展開・複数問の未回答自動ジャンプを経て実 `HarnessHub` へ回答が届く。
  func testQuestionSingleMultiEmptyOptionsAndIncompleteMultiQuestionJumpWithRealHub() throws {
    let env = try makeLiveStream(launcher: nil)
    let (hub, body, stream) = (env.hub, env.body, env.stream)
    defer {
      body.detachForClose()
      Support.shutdown(hub)
    }
    let dock = stream.inquiryDock
    var clock: TimeInterval = 500
    dock.monotonicNow = { clock }

    let askLine = try Support.toolLine(
      "AskUserQuestion",
      [
        "questions": [
          [
            "question": "方針を選んでください", "header": "方針", "multiSelect": false,
            "options": [
              ["label": "案A", "description": "標準"],
              ["label": "案B", "description": "代替"],
            ],
          ],
          [
            "question": "項目を選んでください", "header": "項目", "multiSelect": true,
            "options": [
              ["label": "X", "description": ""],
              ["label": "Y", "description": ""],
              ["label": "Z", "description": ""],
            ],
          ],
          [
            "question": "補足を入力してください", "header": "補足", "multiSelect": false,
            "options": [] as [[String: String]],
          ],
        ]
      ])
    hub.submitHuman(askLine)
    pumpMain(
      until: { stream.inquiries.count == 1 && dock.activeInquiry != nil },
      timeout: Support.timeout, "3 問質問の到着")

    let inquiry = try XCTUnwrap(dock.activeInquiry)
    guard case .question(let questions) = inquiry.kind else {
      return XCTFail("質問型問い合わせが期待される")
    }

    try verifyInitialSelectionGuardAndOtherFocusDiscipline(
      dock: dock, stream: stream, inquiryId: inquiry.id, questions: questions,
      advanceClock: { clock += $0 })
    verifyMultiSelectDefinitionOrderAndIncompleteJump(
      dock: dock, hub: hub, inquiryId: inquiry.id, questions: questions,
      advanceClock: { clock += $0 })
  }

  /// 許可型は `options` 順序と `optionId` 完全一致を保ち、出現・切替時は 1 番目を初期選択＋350ms ガード、
  /// リピート抑止、クリック（`submitPermissionFromClick`）は保護時間経過後に 1 打即送信、例外時はエラー行を表示してクラッシュしない。
  func testPermissionOptionsOrderExactOptionIdGuardClickAndErrorHandling() throws {
    let answerLog = TestScratch.caseDir.appendingPathComponent("perm-answers.log").path
    let script = try HarnessTestSupport.makePythonScript(
      named: "u9_perm_options.py", body: Self.customPermissionPython(answerLogPath: answerLog))
    let env = try makeLiveStream(launcher: { _ in
      HarnessAdapterCommand(executable: script)
    })
    let (hub, body, stream) = (env.hub, env.body, env.stream)
    defer {
      body.detachForClose()
      Support.shutdown(hub)
    }
    let dock = stream.inquiryDock
    var uptime: TimeInterval = 1_000
    dock.monotonicNow = { uptime }

    hub.submitHuman("start-two-perms")
    pumpMain(until: { dock.activeInquiry?.isPermission == true }, timeout: Support.timeout)
    let first = try XCTUnwrap(dock.activeInquiry)

    // 出現時は 1 番目を初期選択し、350ms ガード中は Enter しても誤送信されない。
    XCTAssertEqual(dock.permissionDraft(for: first.id).selectedButtonIndex, 0)
    dock.handleDockKey(.confirm, isRepeat: false)
    XCTAssertEqual(hub.inquiries.count, 1, "出現直後 350ms 以内の Enter で誤送信しない")

    // 不正 optionId 送信はエラー表示に留まりクラッシュしない。
    uptime += 0.5
    dock.submitPermissionFromClick(inquiryId: first.id, optionId: "nonexistent_option")
    XCTAssertNotNil(dock.errorMessage, "例外時はドック内へエラーを表示する")
    XCTAssertEqual(hub.inquiries.count, 1)

    // リピート数字・確定は無視し、非リピートの数字選択＋Enter で 2 番目の optionId を完全一致送信。
    dock.togglePermissionRawInput()
    XCTAssertTrue(dock.permissionDraft(for: first.id).isRawInputExpanded)
    dock.handleDockKey(.digit(1), isRepeat: true)
    XCTAssertEqual(dock.permissionDraft(for: first.id).selectedButtonIndex, 0, "リピート数字は無視する")
    dock.handleDockKey(.digit(1), isRepeat: false)
    XCTAssertEqual(dock.permissionDraft(for: first.id).selectedButtonIndex, 1)
    dock.handleDockKey(.confirm, isRepeat: true)
    XCTAssertEqual(hub.inquiries.count, 1, "リピート Enter は誤送信しない")
    dock.handleDockKey(.confirm, isRepeat: false)
    XCTAssertNil(dock.errorMessage)

    // 2 件目到着: 1 番目を初期選択＋350ms 保護再起動、保護時間経過後のクリックで 1 打即送信。
    pumpMain(
      until: { dock.activeInquiry != nil && dock.activeInquiry?.id != first.id },
      timeout: Support.timeout, "2 件目の許可要求到着")
    let second = try XCTUnwrap(dock.activeInquiry)
    XCTAssertEqual(dock.permissionDraft(for: second.id).selectedButtonIndex, 0)
    uptime += 0.5
    dock.submitPermissionFromClick(inquiryId: second.id, optionId: "opt_reject_custom")
    Support.waitForOutcomes(in: hub, atLeast: 1)

    let lines = try String(contentsOfFile: answerLog, encoding: .utf8)
      .split(separator: "\n").map(String.init)
    XCTAssertEqual(lines, ["opt_allow_always", "opt_reject_custom"])
  }

  /// 複数問い合わせで `inquiryId` 錨と下書き辞書が保持され、解消済み ID は自動掃除され、
  /// 発信元セッション不一致の問い合わせから `inspectSession` で該当セッションへ切り替えられる。
  func testMultipleInquiriesAnchorDraftPreservationCleanupAndSourceSessionOpen() {
    let q1 = HarnessInquiry(
      id: "q1", sessionId: "s2",
      kind: .question(questions: [
        HarnessUserQuestion(
          question: "q1", header: "H1",
          options: [HarnessUserQuestionOption(label: "A", description: "")], multiSelect: false)
      ]))
    let p1 = HarnessInquiry(
      id: "p1", sessionId: "s5",
      kind: .permission(
        HarnessPermissionInquiry(
          toolCallId: "tc1", title: "Run",
          options: [HarnessACPPermissionOption(optionId: "allow", name: "Allow", kind: .allowOnce)],
          rawInput: "{\"cmd\":\"ls\"}")))
    let q0 = HarnessInquiry(
      id: "q0", sessionId: "s1",
      kind: .question(questions: [
        HarnessUserQuestion(question: "q0", header: "H0", options: [], multiSelect: false)
      ]))

    let stream = DesignSceneFixtures.makeLiveStreamModel(inquiries: [q1, p1], hasRunningTurn: true)
    let dock = stream.inquiryDock
    XCTAssertEqual(dock.activeInquiryId, "q1")
    dock.selectSingleOption(at: 1, focusOtherIfSelected: false)
    dock.updateOtherText("draft-q1", inquiryId: "q1", questionIndex: 0)

    // p1 へ巡回して rawInput 展開。
    dock.cycleInquiry(delta: 1)
    XCTAssertEqual(dock.activeInquiryId, "p1")
    dock.togglePermissionRawInput()
    XCTAssertTrue(dock.permissionDraft(for: "p1").isRawInputExpanded)

    // 先頭に q0 が追加されても activeInquiryId == "p1" の錨と q1/p1 下書きを維持。
    dock.sync(inquiries: [q0, q1, p1])
    XCTAssertEqual(dock.activeInquiryId, "p1", "先頭追加でも ID 錨を維持する")
    XCTAssertEqual(dock.questionDraftsById["q1"]?.items.first?.otherText, "draft-q1")
    XCTAssertTrue(dock.permissionDraftsById["p1"]?.isRawInputExpanded == true)

    // 発信元不一致（現在 s1、問い合わせ p1 は s5）で「開く」操作 → s5 へ切替。
    XCTAssertEqual(stream.activeDisplayedSessionId, "s1")
    XCTAssertNotEqual(p1.sessionId, stream.activeDisplayedSessionId)
    stream.inspectSession(p1.sessionId)
    XCTAssertEqual(stream.activeDisplayedSessionId, "s5")

    // p1 解消: permissionDraftsById["p1"] が自動掃除され、先頭 q0 へ移る（q1 下書きは残る）。
    dock.sync(inquiries: [q0, q1])
    XCTAssertNil(dock.permissionDraftsById["p1"], "解消済み ID の下書きは自動掃除される")
    XCTAssertEqual(dock.activeInquiryId, "q0")
    XCTAssertEqual(dock.questionDraftsById["q1"]?.items.first?.otherText, "draft-q1")

    // 全解消で全下書き掃除。
    dock.sync(inquiries: [])
    XCTAssertTrue(dock.questionDraftsById.isEmpty)
    XCTAssertTrue(dock.permissionDraftsById.isEmpty)
    XCTAssertNil(dock.activeInquiryId)
  }
}

extension HarnessInquiryDockTests {
  func mountDockWindow(
    dock: HarnessInquiryDockModel,
    stream: HarnessStreamModel
  ) throws -> (OrbeWindowFake, HarnessInquiryFocusView) {
    let host = try XCTUnwrap(stream.boundBody?.hostView)
    let window = OrbeWindowFake(
      contentRect: NSRect(x: 0, y: 0, width: 760, height: 480),
      styleMask: [.borderless], backing: .buffered, defer: false)
    let hosting = NSHostingView(
      rootView: HarnessInquiryDockView(model: dock, stream: stream)
        .frame(width: 760)
        .environment(\.localization, LocalizationStore(language: .ja))
        .environment(\.chromeFontResolver, ChromeFontResolver())
    )
    host.setContent(hosting)
    window.contentView = host
    window.onFirstResponderChange = { [weak stream] responder in
      MainActor.assumeIsolated { stream?.syncFirstResponder(responder) }
    }
    pumpMain(
      until: {
        window.contentView?.layoutSubtreeIfNeeded()
        return stream.focusCoordinator.dockFocusView?.window != nil
      },
      timeout: Support.timeout, "実 HarnessInquiryDockView のフォーカサーがマウントされる")
    let focusView = try XCTUnwrap(stream.focusCoordinator.dockFocusView)
    window.makeFirstResponder(focusView)
    nextTurn()
    XCTAssertEqual(stream.focusCoordinator.activeFocus, .dock)
    return (window, focusView)
  }

  private func verifyInitialSelectionGuardAndOtherFocusDiscipline(
    dock: HarnessInquiryDockModel,
    stream: HarnessStreamModel,
    inquiryId: String,
    questions: [HarnessUserQuestion],
    advanceClock: (TimeInterval) -> Void
  ) throws {
    let (window, focusView) = try mountDockWindow(dock: dock, stream: stream)
    defer {
      window.onFirstResponderChange = nil
      window.contentView = nil
    }

    // 1 問目は初回表示で 1 番目を選択済み、未閲覧の 2・3 問目は未選択・未回答のまま。
    let initialDraft = dock.questionDraft(for: inquiryId, count: 3)
    XCTAssertEqual(initialDraft.items[0].selectedOptionIndex, 0, "単一選択ありは 1 番目を初期選択する")
    XCTAssertNil(initialDraft.items[1].cursorIndex, "未閲覧の 2 問目はカーソル未設定のまま保つ")
    XCTAssertFalse(
      dock.isQuestionAnswered(at: 1, in: inquiryId, questions: questions),
      "未閲覧の 2 問目は未回答のまま保つ")
    XCTAssertNil(initialDraft.items[2].selectedOptionIndex, "未閲覧の 3 問目は未選択のまま保つ")
    XCTAssertFalse(
      dock.isQuestionAnswered(at: 2, in: inquiryId, questions: questions),
      "未閲覧の 3 問目は未回答のまま保つ")
    XCTAssertTrue(dock.canTriggerPrimaryQuestionButton(inquiryId: inquiryId, questions: questions))

    // 350ms ガード中は Enter が抑止され、リピート数字も無視される。
    dock.handleDockKey(.confirm, isRepeat: false)
    XCTAssertEqual(dock.questionDraft(for: inquiryId, count: 3).currentQuestionIndex, 0)
    dock.handleDockKey(.digit(1), isRepeat: true)
    XCTAssertEqual(dock.questionDraft(for: inquiryId, count: 3).items[0].selectedOptionIndex, 0)

    // 「その他」行（index 2）へキーボード選択しても即座には dockOther へ焦点を奪わない。
    dock.handleDockKey(.digit(2), isRepeat: false)
    XCTAssertEqual(dock.questionDraft(for: inquiryId, count: 3).items[0].selectedOptionIndex, 2)
    XCTAssertFalse(
      dock.canTriggerPrimaryQuestionButton(inquiryId: inquiryId, questions: questions),
      "空の「その他」では主ボタン無効")
    XCTAssertTrue(dock.isOtherInputAvailable)
    pumpMain(
      until: {
        window.contentView?.layoutSubtreeIfNeeded()
        return stream.focusCoordinator.dockOtherTextView?.window != nil
      },
      timeout: Support.timeout, "「その他」入力欄がマウントされる")
    XCTAssertTrue(
      window.firstResponder === focusView,
      "キーボード選択で「その他」欄がマウントされても焦点を奪わない")

    // 350ms 経過後の空「その他」Enter で初めて明示的に dockOther へ焦点が移る。
    advanceClock(0.5)
    dock.handleDockKey(.confirm, isRepeat: false)
    let other = try XCTUnwrap(stream.focusCoordinator.dockOtherTextView)
    XCTAssertTrue(
      window.firstResponder === other, "空「その他」での明示 Enter のみ自由入力欄へ焦点を移す")

    // 未選択「その他」クリック初回展開: 未マウント状態からの遅延マウント着地で dockOther へ移る。
    dock.selectSingleOption(at: 0, focusOtherIfSelected: false)
    pumpMain(
      until: {
        window.contentView?.layoutSubtreeIfNeeded()
        return stream.focusCoordinator.dockOtherTextView == nil
      },
      timeout: Support.timeout, "他選択肢選択で「その他」入力欄がアンマウントされる")
    dock.selectSingleOption(at: 2, focusOtherIfSelected: true)
    pumpMain(
      until: {
        window.contentView?.layoutSubtreeIfNeeded()
        guard let mountedOther = stream.focusCoordinator.dockOtherTextView else { return false }
        return mountedOther.window != nil && window.firstResponder === mountedOther
      },
      timeout: Support.timeout, "未選択「その他」初回展開でも遅延マウント着地で自由入力欄へ移る")
  }

  private func verifyMultiSelectDefinitionOrderAndIncompleteJump(
    dock: HarnessInquiryDockModel,
    hub: HarnessHub,
    inquiryId: String,
    questions: [HarnessUserQuestion],
    advanceClock: (TimeInterval) -> Void
  ) {
    // 問 0 を未回答のまま期限切れ後に問 1 へ移動 → 初回表示 cursor=0・未チェックかつ 350ms ガード再起動。
    advanceClock(0.5)
    dock.selectQuestionTab(1)
    XCTAssertEqual(dock.questionDraft(for: inquiryId, count: 3).items[1].cursorIndex, 0)
    XCTAssertEqual(dock.questionDraft(for: inquiryId, count: 3).items[1].checkedIndices, [])
    dock.handleDockKey(.digit(2), isRepeat: false)  // Z
    dock.handleDockKey(.space, isRepeat: false)  // cursor=2(Z) を外す → 再トグルで Z を戻す
    dock.handleDockKey(.space, isRepeat: false)
    dock.handleDockKey(.digit(0), isRepeat: false)  // X
    dock.handleDockKey(.digit(3), isRepeat: false)  // その他チェック
    dock.updateOtherText("  custom  ", inquiryId: inquiryId, questionIndex: 1)
    let formatted = dock.formattedAnswer(
      for: questions[1], draft: dock.questionDraft(for: inquiryId, count: 3).items[1])
    XCTAssertEqual(formatted, "X, Z, custom", "複数選択は定義順ラベル＋トリム済みその他を ', ' 連結")

    // selectQuestionTab 直後 350ms 未満の確定・Esc は抑止され、経過後の確定で問 2 へ自動遷移する。
    dock.handleDockKey(.confirm, isRepeat: false)
    dock.handleDockEscape()
    XCTAssertEqual(dock.questionDraft(for: inquiryId, count: 3).currentQuestionIndex, 1)
    XCTAssertEqual(hub.inquiries.count, 1, "問タブ切替直後 350ms 未満は確定・Esc 中断を抑止する")
    advanceClock(0.5)
    dock.handleDockKey(.confirm, isRepeat: false)
    XCTAssertEqual(dock.questionDraft(for: inquiryId, count: 3).currentQuestionIndex, 2)
    XCTAssertNil(
      dock.questionDraft(for: inquiryId, count: 3).items[2].selectedOptionIndex,
      "選択肢 0 件の問では「その他」を自動展開しない")
    dock.handleDockEscape()
    XCTAssertEqual(hub.inquiries.count, 1, "次問自動遷移直後 350ms 未満は Esc 中断を抑止する")
    dock.selectSingleOption(at: 0, focusOtherIfSelected: false)
    dock.updateOtherText("only-other", inquiryId: inquiryId, questionIndex: 2)
    dock.handleDockKey(.confirm, isRepeat: false)
    dock.handleOtherTextCommit(inquiryId: inquiryId)
    XCTAssertEqual(
      dock.questionDraft(for: inquiryId, count: 3).currentQuestionIndex, 2,
      "次問自動遷移直後 350ms 未満は確定を抑止する")

    // 問 0 は未回答のままなので最終問確定でも送信せず問 0 へ自動ジャンプし 350ms ガードを再起動する。
    advanceClock(0.5)
    XCTAssertFalse(dock.canTriggerPrimaryQuestionButton(inquiryId: inquiryId, questions: questions))
    dock.handleOtherTextCommit(inquiryId: inquiryId)
    XCTAssertEqual(hub.inquiries.count, 1, "未回答問が残る間は送信しない")
    XCTAssertEqual(
      dock.questionDraft(for: inquiryId, count: 3).currentQuestionIndex, 0,
      "未回答の最初の問（問 0）へ自動ジャンプする")
    dock.handleDockEscape()
    XCTAssertEqual(hub.inquiries.count, 1, "未回答問への自動ジャンプ直後 350ms 未満も Esc 中断を抑止する")

    // 問 0 で「案B」を選び、最終問から確定すると全 3 問の回答が実ハブへ送信される。
    dock.handleDockKey(.digit(1), isRepeat: false)
    dock.selectQuestionTab(2)
    XCTAssertTrue(dock.canTriggerPrimaryQuestionButton(inquiryId: inquiryId, questions: questions))
    advanceClock(0.5)
    dock.handleOtherTextCommit(inquiryId: inquiryId)
    XCTAssertTrue(hub.inquiries.isEmpty, "全問回答済みの確定で実ハブへ回答が受理される")
    XCTAssertTrue(
      hub.entries(forSession: "s1").contains(
        .userAnswered(question: inquiryId, answers: ["案B", "X, Z, custom", "only-other"])))
    Support.waitForOutcomes(in: hub, atLeast: 1)
  }

  struct LiveStreamFixture {
    let hub: HarnessHub
    let body: HarnessTabBody
    let stream: HarnessStreamModel
  }

  func makeLiveStream(
    launcher: HarnessAdapterLauncher? = nil,
    contextProvider: HarnessContextProvider = HarnessEmptyContextProvider()
  ) throws -> LiveStreamFixture {
    let options = Support.makeOptions(launcher: launcher, contextProvider: contextProvider)
    let hub = try Support.awaitMain { try await HarnessHub.start(options) }
    let body = HarnessTabBody(
      conversationId: try XCTUnwrap(UUID(uuidString: hub.conversationId)),
      cwd: hub.cwd, hostView: HarnessTabHostView(), binding: .fresh())
    let stream = HarnessStreamModel(body: body)
    body.onChange = { [weak stream] change in
      MainActor.assumeIsolated { stream?.handleBodyChange(change) }
    }
    body.attachHub(hub)
    return LiveStreamFixture(hub: hub, body: body, stream: stream)
  }
}
