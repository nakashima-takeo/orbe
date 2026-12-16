import AppKit
import Foundation
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

/// 確認・許可ドック（`HarnessInquiryDockModel` と `HarnessStreamModel` 結線）の誤確定防止
/// （初期未選択・2 段確定・リピート抑止）、質問型の単一/複数選択・常設「その他」・空 `options`・
/// 複数問未回答ジャンプ、許可型の `options` 順序・`optionId` 完全一致・クリック即送信・エラー表示、
/// および複数問い合わせの ID 錨・下書き辞書保持＆掃除・発信元セッション切替を守る。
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

  /// 質問型で初期未選択・リピート抑止・単一/複数選択フォーマット（定義順＋「その他」`", "` 連結）・
  /// 空 `options` 常設「その他」・複数問の未回答自動ジャンプを経て実 `HarnessHub` へ回答が届く。
  func testQuestionSingleMultiEmptyOptionsAndIncompleteMultiQuestionJumpWithRealHub() throws {
    let env = try makeLiveStream(launcher: nil)
    let (hub, body, stream) = (env.hub, env.body, env.stream)
    defer {
      body.detachForClose()
      Support.shutdown(hub)
    }
    let dock = stream.inquiryDock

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

    try verifyInitialUnselectedAndOtherFocusDiscipline(
      dock: dock, stream: stream, inquiryId: inquiry.id, questions: questions)
    verifyMultiSelectDefinitionOrderAndIncompleteJump(
      dock: dock, hub: hub, inquiryId: inquiry.id, questions: questions)
  }

  /// 許可型は `options` 順序と `optionId` 完全一致を保ち、キーボードは初期未選択 2 段確定＋リピート抑止、
  /// クリック（`submitPermissionFromClick`）は保護時間経過後に 1 打即送信、例外時はエラー行を表示してクラッシュしない。
  func testPermissionOptionsOrderExactOptionIdTwoStepVsClickAndErrorHandling() throws {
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

    // 初期未選択で Enter しても送信されない。
    XCTAssertNil(dock.permissionDraft(for: first.id).selectedButtonIndex)
    dock.handleDockKey(.confirm, isRepeat: false)
    XCTAssertEqual(hub.inquiries.count, 1, "初期未選択の Enter で誤送信しない")

    // 不正 optionId 送信はエラー表示に留まりクラッシュしない。
    uptime += 0.5
    dock.submitPermissionFromClick(inquiryId: first.id, optionId: "nonexistent_option")
    XCTAssertNotNil(dock.errorMessage, "例外時はドック内へエラーを表示する")
    XCTAssertEqual(hub.inquiries.count, 1)

    // リピート数字・確定は無視し、非リピートの数字選択＋Enter で 2 番目の optionId を完全一致送信。
    dock.togglePermissionRawInput()
    XCTAssertTrue(dock.permissionDraft(for: first.id).isRawInputExpanded)
    dock.handleDockKey(.digit(1), isRepeat: true)
    XCTAssertNil(dock.permissionDraft(for: first.id).selectedButtonIndex, "リピート数字は無視する")
    dock.handleDockKey(.digit(1), isRepeat: false)
    XCTAssertEqual(dock.permissionDraft(for: first.id).selectedButtonIndex, 1)
    dock.handleDockKey(.confirm, isRepeat: true)
    XCTAssertEqual(hub.inquiries.count, 1, "リピート Enter は誤送信しない")
    dock.handleDockKey(.confirm, isRepeat: false)
    XCTAssertNil(dock.errorMessage)

    // 2 件目到着: 未選択のまま保護時間経過後のクリック（submitPermissionFromClick）で 1 打即送信。
    pumpMain(
      until: { dock.activeInquiry != nil && dock.activeInquiry?.id != first.id },
      timeout: Support.timeout, "2 件目の許可要求到着")
    let second = try XCTUnwrap(dock.activeInquiry)
    XCTAssertNil(dock.permissionDraft(for: second.id).selectedButtonIndex)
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

  private func verifyInitialUnselectedAndOtherFocusDiscipline(
    dock: HarnessInquiryDockModel,
    stream: HarnessStreamModel,
    inquiryId: String,
    questions: [HarnessUserQuestion]
  ) throws {
    let (window, focusView) = try mountDockWindow(dock: dock, stream: stream)
    defer {
      window.onFirstResponderChange = nil
      window.contentView = nil
    }

    // 初期未選択: ボタン無効・Enter 無効・リピート無効。
    XCTAssertFalse(dock.canTriggerPrimaryQuestionButton(inquiryId: inquiryId, questions: questions))
    dock.handleDockKey(.confirm, isRepeat: false)
    XCTAssertEqual(dock.questionDraft(for: inquiryId, count: 3).currentQuestionIndex, 0)
    dock.handleDockKey(.digit(0), isRepeat: true)
    XCTAssertNil(dock.questionDraft(for: inquiryId, count: 3).items[0].selectedOptionIndex)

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

    // 空の「その他」で Enter を押して初めて明示的に dockOther へ焦点が移る。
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
    questions: [HarnessUserQuestion]
  ) {
    // 問 0 を未回答のまま → 問 1（複数選択）へ移動し、逆順で Z(2)・X(0)・「その他」(3) をトグル。
    dock.selectQuestionTab(1)
    dock.handleDockKey(.down, isRepeat: false)  // cursor -> 0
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

    // 問 1 確定 → 問 2（空 options 問）へ進む。
    dock.handleDockKey(.confirm, isRepeat: false)
    XCTAssertEqual(dock.questionDraft(for: inquiryId, count: 3).currentQuestionIndex, 2)
    dock.selectSingleOption(at: 0, focusOtherIfSelected: false)
    dock.updateOtherText("only-other", inquiryId: inquiryId, questionIndex: 2)

    // 問 0 はまだ空「その他」（未回答）のままなので、最終問確定でも送信せず問 0 へ自動ジャンプする。
    XCTAssertFalse(dock.canTriggerPrimaryQuestionButton(inquiryId: inquiryId, questions: questions))
    dock.handleOtherTextCommit()
    XCTAssertEqual(hub.inquiries.count, 1, "未回答問が残る間は送信しない")
    XCTAssertEqual(
      dock.questionDraft(for: inquiryId, count: 3).currentQuestionIndex, 0,
      "未回答の最初の問（問 0）へ自動ジャンプする")

    // 問 0 で「案B」を選び、最終問から確定すると全 3 問の回答が実ハブへ送信される。
    dock.handleDockKey(.digit(1), isRepeat: false)
    dock.selectQuestionTab(2)
    XCTAssertTrue(dock.canTriggerPrimaryQuestionButton(inquiryId: inquiryId, questions: questions))
    dock.handleOtherTextCommit()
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

  private static func customPermissionPython(answerLogPath: String) -> String {
    """
    import json, sys
    log_path = \(HarnessEngineTests.jsonLiteral(answerLogPath))
    prompt_id = None
    def send(obj):
      print(json.dumps(obj), flush=True)
    def perm_options():
      return [
        {"optionId": "opt_allow_once", "name": "今回のみ", "kind": "allow_once"},
        {"optionId": "opt_allow_always", "name": "常に許可", "kind": "allow_always"},
        {"optionId": "opt_reject_custom", "name": "拒否", "kind": "reject_once"}
      ]
    for line in sys.stdin:
      msg = json.loads(line)
      m, mid = msg.get("method"), msg.get("id")
      if m == "initialize":
        send({"jsonrpc":"2.0","id":mid,"result":{"protocolVersion":1,
          "agentCapabilities":{"sessionCapabilities":{"resume":{},"systemPrompt":{}}}}})
      elif m == "session/new":
        mo = \(HarnessTestSupport.defaultModeConfigOptionPython)
        send({"jsonrpc":"2.0","id":mid,"result":{"sessionId":"s1","configOptions":[mo]}})
      elif m == "session/prompt":
        prompt_id = mid
        send({"jsonrpc":"2.0","id":"perm1","method":"session/request_permission","params":{
          "sessionId":"s1","toolCall":{"toolCallId":"t1","title":"Bash 1","kind":"execute",
          "rawInput":{"cmd":"echo 1"}},"options":perm_options()}})
      elif mid == "perm1" and "result" in msg:
        open(log_path, "a").write(msg["result"]["outcome"]["optionId"] + "\\n")
        send({"jsonrpc":"2.0","id":"perm2","method":"session/request_permission","params":{
          "sessionId":"s1","toolCall":{"toolCallId":"t2","title":"Bash 2","kind":"execute"},
          "options":perm_options()}})
      elif mid == "perm2" and "result" in msg:
        open(log_path, "a").write(msg["result"]["outcome"]["optionId"] + "\\n")
        send({"jsonrpc":"2.0","id":prompt_id,"result":{"stopReason":"end_turn"}})
    """
  }
}
