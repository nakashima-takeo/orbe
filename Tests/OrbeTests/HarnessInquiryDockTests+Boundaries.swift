import AppKit
import Foundation
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

/// 確認・許可ドックのキー境界・空 `options`・非先頭 `selectInquiry`・複数選択「その他」遅延着地・
/// `prefersOtherInput` 維持・許可初回出現時の 350ms クリック保護＆`inquiryId` 照合・
/// IME 変換中のタブ／ページャ切替確定と束縛 `updateOtherText` を守る。
extension HarnessInquiryDockTests {
  /// ドックキー境界（`handleOtherTextMoveUp` 1/2 行目、質問型 `←→`/単一 `↑↓`/`Space`/`.space` リピート抑止、
  /// 許可型 `←→↑↓`/`Space`/空 `options`、複数問い合わせ時の非先頭 `selectInquiry(forSession:)`）を守る。
  func testDockKeyBoundariesMoveUpEmptyOptionsAndNonHeadSessionSelect() throws {
    let qTwo = HarnessInquiry(
      id: "q-two", sessionId: "s1",
      kind: .question(questions: [
        HarnessUserQuestion(
          question: "Q1", header: "H1",
          options: [
            HarnessUserQuestionOption(label: "A", description: ""),
            HarnessUserQuestionOption(label: "B", description: ""),
          ],
          multiSelect: false),
        HarnessUserQuestion(
          question: "Q2", header: "H2",
          options: [HarnessUserQuestionOption(label: "M1", description: "")],
          multiSelect: true),
      ]))
    let pEmpty = HarnessInquiry(
      id: "p-empty", sessionId: "s2",
      kind: .permission(HarnessPermissionInquiry(toolCallId: "te", title: "Empty", options: [])))
    let pThree = HarnessInquiry(
      id: "p-three", sessionId: "s3",
      kind: .permission(
        HarnessPermissionInquiry(
          toolCallId: "t3", title: "Run",
          options: [
            HarnessACPPermissionOption(optionId: "o1", name: "1", kind: .allowOnce),
            HarnessACPPermissionOption(optionId: "o2", name: "2", kind: .allowAlways),
            HarnessACPPermissionOption(optionId: "o3", name: "3", kind: .rejectOnce),
          ])))

    let stream = DesignSceneFixtures.makeLiveStreamModel(
      inquiries: [qTwo, pEmpty, pThree], hasRunningTurn: true)
    let dock = stream.inquiryDock
    dock.monotonicNow = { 1_000 }

    // 1. 質問型: 初期選択 0 から単一 ↑/↓ 循環・Space 維持・←→ 問タブ切替・複数 .space リピート抑止。
    XCTAssertEqual(dock.questionDraft(for: "q-two", count: 2).items[0].selectedOptionIndex, 0)
    dock.handleDockKey(.up, isRepeat: false)
    XCTAssertEqual(dock.questionDraft(for: "q-two", count: 2).items[0].selectedOptionIndex, 2)
    dock.handleDockKey(.down, isRepeat: false)
    XCTAssertEqual(dock.questionDraft(for: "q-two", count: 2).items[0].selectedOptionIndex, 0)
    dock.handleDockKey(.down, isRepeat: false)
    XCTAssertEqual(dock.questionDraft(for: "q-two", count: 2).items[0].selectedOptionIndex, 1)
    dock.handleDockKey(.space, isRepeat: false)
    XCTAssertEqual(
      dock.questionDraft(for: "q-two", count: 2).items[0].selectedOptionIndex, 1,
      "単一選択で既に選択済みの Space は選択を変えない")
    dock.handleDockKey(.right, isRepeat: false)
    XCTAssertEqual(dock.questionDraft(for: "q-two", count: 2).currentQuestionIndex, 1)
    XCTAssertEqual(dock.questionDraft(for: "q-two", count: 2).items[1].cursorIndex, 0)
    dock.handleDockKey(.space, isRepeat: true)
    XCTAssertTrue(
      dock.questionDraft(for: "q-two", count: 2).items[1].checkedIndices.isEmpty,
      ".space リピートはトグルを抑止する")
    dock.handleDockKey(.left, isRepeat: false)
    XCTAssertEqual(dock.questionDraft(for: "q-two", count: 2).currentQuestionIndex, 0)

    // 2. 非先頭セッション指定の selectInquiry(forSession:) と許可型 ←→↑↓ / Space / 空 options。
    assertPermissionDockKeysAndEmptyOptions(dock: dock)

    // 3. handleOtherTextMoveUp: 2 行目では false、1 行目では true。
    try verifyHandleOtherTextMoveUpLineBoundary()
  }

  private func assertPermissionDockKeysAndEmptyOptions(dock: HarnessInquiryDockModel) {
    dock.selectInquiry(forSession: "s2")
    XCTAssertEqual(dock.activeInquiryId, "p-empty", "非先頭の s2 問い合わせへ切り替わる")
    for key in [HarnessDockKey.left, .right, .up, .down, .space, .confirm, .digit(0)] {
      dock.handleDockKey(key, isRepeat: false)
    }
    XCTAssertNil(dock.permissionDraft(for: "p-empty").selectedButtonIndex, "空 options で安全に no-op")

    dock.selectInquiry(forSession: "s3")
    XCTAssertEqual(dock.activeInquiryId, "p-three")
    dock.handleDockKey(.space, isRepeat: false)
    XCTAssertEqual(dock.permissionDraft(for: "p-three").selectedButtonIndex, 0)
    dock.handleDockKey(.left, isRepeat: false)
    XCTAssertEqual(dock.permissionDraft(for: "p-three").selectedButtonIndex, 2)
    dock.handleDockKey(.right, isRepeat: false)
    XCTAssertEqual(dock.permissionDraft(for: "p-three").selectedButtonIndex, 0)
    dock.handleDockKey(.up, isRepeat: false)
    XCTAssertEqual(dock.permissionDraft(for: "p-three").selectedButtonIndex, 2)
    dock.handleDockKey(.down, isRepeat: false)
    XCTAssertEqual(dock.permissionDraft(for: "p-three").selectedButtonIndex, 0)
  }

  /// 複数選択の未チェック「その他」行 `Enter` で遅延マウント着地が成立し、
  /// 未マウント中・マウント中ともに `prefersOtherInput` が `dockFocusView` に上書きされない。
  func testMultiSelectOtherEnterDelayedMountLandingAndPrefersOtherInput() throws {
    let env = try makeLiveStream(launcher: nil)
    let (hub, body, stream) = (env.hub, env.body, env.stream)
    defer {
      body.detachForClose()
      Support.shutdown(hub)
    }
    let askLine = try Support.toolLine(
      "AskUserQuestion",
      [
        "questions": [
          [
            "question": "複数選択", "header": "複数", "multiSelect": true,
            "options": [["label": "A", "description": ""]],
          ]
        ]
      ])
    hub.submitHuman(askLine)
    pumpMain(until: { stream.inquiryDock.activeInquiry != nil }, timeout: Support.timeout)
    let dock = stream.inquiryDock
    var clock: TimeInterval = 2_000
    dock.monotonicNow = { clock }
    let (window, focusView) = try mountDockWindow(dock: dock, stream: stream)
    defer {
      window.onFirstResponderChange = nil
      window.contentView = nil
    }

    // カーソルを「その他」(index 1) へ移動し、350ms 経過後の未チェック状態から Enter → チェック＋遅延マウント着地。
    XCTAssertNil(stream.focusCoordinator.dockOtherTextView)
    let inquiryId = try XCTUnwrap(dock.activeInquiryId)
    XCTAssertEqual(dock.questionDraft(for: inquiryId, count: 1).items[0].cursorIndex, 0)
    dock.handleDockKey(.up, isRepeat: false)
    clock += 0.5
    dock.handleDockKey(.confirm, isRepeat: false)
    XCTAssertNil(
      stream.resolveFocusTarget(),
      "その他欄の未マウント中は prefersOtherInput を保ち dockFocusView へフォールバックしない")
    stream.handleDockFocusViewAttached()
    XCTAssertTrue(window.firstResponder === focusView)

    pumpMain(
      until: {
        window.contentView?.layoutSubtreeIfNeeded()
        guard let other = stream.focusCoordinator.dockOtherTextView else { return false }
        return other.window != nil && window.firstResponder === other
      },
      timeout: Support.timeout, "複数選択の未チェック「その他」Enter で遅延マウント着地が成立する")
    let mountedOther = try XCTUnwrap(stream.focusCoordinator.dockOtherTextView)
    XCTAssertTrue(
      stream.resolveFocusTarget() === mountedOther,
      "マウント後は resolveFocusTarget も prefersOtherInput に従い dockOtherTextView を返す")
  }

  /// 許可ドック初回出現時の 350ms 単調時計クリック保護、`inquiryId` 不一致拒否、および
  /// 保護経過後の押し直し成功を守る。
  func testPermissionInitialClickGuardInquiryIdMismatchAndRetryAfterInterval() throws {
    let env = try makeLiveStream(launcher: nil)
    let (hub, body, stream) = (env.hub, env.body, env.stream)
    defer {
      body.detachForClose()
      Support.shutdown(hub)
    }
    let dock = stream.inquiryDock
    var clock: TimeInterval = 10_000
    dock.monotonicNow = { clock }

    hub.submitHuman("!permission perm-guard")
    let perm = try Support.waitForPermission(in: hub, title: "perm-guard", sessionId: "s1")
    pumpMain(until: { dock.activeInquiry?.id == perm.id }, timeout: Support.timeout)

    // 1. 出現直後（< 350ms）のクリックは保護されて送信されず、350ms 経過直後の押し直しで成功する。
    clock += 0.34
    dock.submitPermissionFromClick(inquiryId: perm.id, optionId: "allow")
    XCTAssertEqual(hub.inquiries.count, 1, "350ms 未満のクリックは誤承認しない")

    clock += 0.01
    dock.submitPermissionFromClick(inquiryId: "stale-other-id", optionId: "allow")
    XCTAssertEqual(hub.inquiries.count, 1, "350ms 経過後も inquiryId 不一致では承認しない")

    dock.submitPermissionFromClick(inquiryId: perm.id, optionId: "allow")
    XCTAssertTrue(hub.inquiries.isEmpty, "保護期間内のクリック直後でも 350ms 経過後の押し直しは成功する")
  }

  /// 質問カードの主ボタン（`triggerPrimaryQuestionButton`）およびカード内「中断」ボタン（`interruptFromClick`）が
  /// 350ms ガードと `inquiryId` 一致を強制し、複数問「次へ」の 350ms 内連打で未閲覧問の初期選択を誤送信しないことを守る。
  func testQuestionPrimaryAndInterruptClickRespect350msGuardAndInquiryId() throws {
    let env = try makeLiveStream(launcher: nil)
    let (hub, body, stream) = (env.hub, env.body, env.stream)
    defer {
      body.detachForClose()
      Support.shutdown(hub)
    }
    let dock = stream.inquiryDock
    var clock: TimeInterval = 12_000
    dock.monotonicNow = { clock }

    let askLine = try Support.toolLine(
      "AskUserQuestion",
      [
        "questions": [
          [
            "question": "1 問目", "header": "問1", "multiSelect": false,
            "options": [["label": "A", "description": ""], ["label": "B", "description": ""]],
          ],
          [
            "question": "2 問目", "header": "問2", "multiSelect": false,
            "options": [["label": "C", "description": ""], ["label": "D", "description": ""]],
          ],
        ]
      ])
    hub.submitHuman(askLine)
    pumpMain(until: { dock.activeInquiry != nil }, timeout: Support.timeout)
    let inquiryId = try XCTUnwrap(dock.activeInquiryId)

    // 1. 出現直後 350ms 未満は主ボタン・中断ボタンともに抑止する。
    clock += 0.34
    dock.triggerPrimaryQuestionButton(inquiryId: inquiryId)
    dock.interruptFromClick(inquiryId: inquiryId)
    XCTAssertEqual(dock.questionDraft(for: inquiryId, count: 2).currentQuestionIndex, 0)
    XCTAssertEqual(hub.inquiries.count, 1, "出現直後 350ms 未満は質問主ボタン・中断ボタンを抑止する")

    // 2. 350ms 経過後も inquiryId 不一致は抑止する。
    clock += 0.01
    dock.triggerPrimaryQuestionButton(inquiryId: "stale-id")
    dock.interruptFromClick(inquiryId: "stale-id")
    XCTAssertEqual(dock.questionDraft(for: inquiryId, count: 2).currentQuestionIndex, 0)
    XCTAssertEqual(hub.inquiries.count, 1, "inquiryId 不一致では主ボタン・中断ボタンを実行しない")

    // 3. 一致 ID で「次へ」→ 2 問目へ移動し初期選択 0 が立つが、直後 350ms 未満の連打・中断は抑止する。
    dock.triggerPrimaryQuestionButton(inquiryId: inquiryId)
    XCTAssertEqual(dock.questionDraft(for: inquiryId, count: 2).currentQuestionIndex, 1)
    XCTAssertEqual(dock.questionDraft(for: inquiryId, count: 2).items[1].selectedOptionIndex, 0)
    clock += 0.10
    dock.triggerPrimaryQuestionButton(inquiryId: inquiryId)
    dock.interruptFromClick(inquiryId: inquiryId)
    XCTAssertEqual(hub.inquiries.count, 1, "「次へ」直後 350ms 未満の連打で未閲覧問を即送信・中断しない")

    // 4. 350ms 経過後の「中断」クリックで会話が一括中断される（対の検証）。
    clock += 0.30
    dock.interruptFromClick(inquiryId: inquiryId)
    pumpMain(until: { hub.inquiries.isEmpty }, timeout: Support.timeout, "350ms 経過後の中断クリックで中断する")
  }

  /// 「その他」欄で IME 変換中に問タブ／ページャを切り替えても確定文字列が切替先の下書きを汚染せず、
  /// `updateOtherText` は明示束縛した `(inquiryId, questionIndex)` のみを更新する。
  func testIMECompositionConfirmOnTabAndPagerSwitchDoesNotCorruptTargetDraft() throws {
    let q1 = HarnessInquiry(
      id: "q1", sessionId: "s1",
      kind: .question(questions: [
        HarnessUserQuestion(question: "Q1-0", header: "H0", options: [], multiSelect: false),
        HarnessUserQuestion(question: "Q1-1", header: "H1", options: [], multiSelect: false),
      ]))
    let q2 = HarnessInquiry(
      id: "q2", sessionId: "s2",
      kind: .question(questions: [
        HarnessUserQuestion(question: "Q2-0", header: "H2", options: [], multiSelect: false)
      ]))
    let body = HarnessTabBody(
      conversationId: UUID(), cwd: "/repo", hostView: HarnessTabHostView(), binding: .fresh())
    defer { body.detachForClose() }
    let stream = DesignSceneFixtures.makeLiveStreamModel(inquiries: [q1, q2], hasRunningTurn: true)
    let dock = stream.inquiryDock

    let window = OrbeWindowFake(
      contentRect: NSRect(x: 0, y: 0, width: 760, height: 480),
      styleMask: [.borderless], backing: .buffered, defer: false)
    let hosting = NSHostingView(
      rootView: HarnessInquiryDockView(model: dock, stream: stream)
        .frame(width: 760)
        .environment(\.localization, LocalizationStore(language: .ja))
        .environment(\.chromeFontResolver, ChromeFontResolver())
    )
    body.hostView.setContent(hosting)
    window.contentView = body.hostView
    defer { window.contentView = nil }

    // 問 0 の「その他」欄を開き、IME 変換未確定のまま問タブ 1 へ切替 → 問 0 に確定され問 1 は空のまま。
    try setMarkedOtherText("にほんご", dock: dock, stream: stream, window: window)
    dock.selectQuestionTab(1)
    XCTAssertEqual(dock.questionDraft(for: "q1", count: 2).items[0].otherText, "にほんご")
    XCTAssertEqual(dock.questionDraft(for: "q1", count: 2).items[1].otherText, "")

    // 問 1 で IME 変換未確定のままページャで q2 へ切替 → q1[1] に確定され q2[0] は空のまま。
    try setMarkedOtherText("へんかん", dock: dock, stream: stream, window: window)
    dock.cycleInquiry(delta: 1)
    XCTAssertEqual(dock.activeInquiryId, "q2")
    XCTAssertEqual(dock.questionDraft(for: "q1", count: 2).items[1].otherText, "へんかん")
    XCTAssertEqual(dock.questionDraft(for: "q2", count: 1).items[0].otherText, "")

    // 束縛 updateOtherText は非アクティブ ID を指定しても指定先のみ更新する。
    dock.updateOtherText("bound-q1", inquiryId: "q1", questionIndex: 0)
    XCTAssertEqual(dock.questionDraft(for: "q1", count: 2).items[0].otherText, "bound-q1")
    XCTAssertEqual(dock.questionDraft(for: "q2", count: 1).items[0].otherText, "")
  }

  private func setMarkedOtherText(
    _ text: String,
    dock: HarnessInquiryDockModel,
    stream: HarnessStreamModel,
    window: OrbeWindowFake
  ) throws {
    dock.selectSingleOption(at: 0, focusOtherIfSelected: false)
    pumpMain(
      until: {
        window.contentView?.layoutSubtreeIfNeeded()
        return stream.focusCoordinator.dockOtherTextView?.window != nil
      },
      timeout: Support.timeout)
    let otherView = try XCTUnwrap(stream.focusCoordinator.dockOtherTextView)
    window.makeFirstResponder(otherView)
    otherView.setMarkedText(
      text, selectedRange: NSRange(location: text.utf16.count, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0))
  }

  private func verifyHandleOtherTextMoveUpLineBoundary() throws {
    let q = HarnessInquiry(
      id: "q-up", sessionId: "s1",
      kind: .question(questions: [
        HarnessUserQuestion(question: "Q", header: "H", options: [], multiSelect: false)
      ]))
    let body = HarnessTabBody(
      conversationId: UUID(), cwd: "/repo", hostView: HarnessTabHostView(), binding: .fresh())
    defer { body.detachForClose() }
    let stream = DesignSceneFixtures.makeLiveStreamModel(inquiries: [q], hasRunningTurn: true)
    let window = OrbeWindowFake(
      contentRect: NSRect(x: 0, y: 0, width: 400, height: 200),
      styleMask: [.borderless], backing: .buffered, defer: false)
    let field = MessageTextView(
      metrics: .init(
        font: .systemFont(ofSize: 13), height: 22, lineHeight: 22, leading: 0, trailing: 0))
    field.frame = NSRect(x: 0, y: 0, width: 300, height: 80)
    let dockView = HarnessInquiryFocusView()
    body.hostView.addSubview(field)
    body.hostView.addSubview(dockView)
    window.contentView = body.hostView
    defer { window.contentView = nil }

    stream.focusCoordinator.registerDockFocus(dockView)
    stream.focusCoordinator.registerDockOther(field)
    window.makeFirstResponder(field)
    field.string = "line1\nline2"
    field.layoutManager?.ensureLayout(for: try XCTUnwrap(field.textContainer))

    field.setSelectedRange(NSRange(location: 11, length: 0))
    XCTAssertFalse(stream.inquiryDock.handleOtherTextMoveUp(), "2 行目の ↑ はドックへ抜けない")
    field.setSelectedRange(NSRange(location: 0, length: 0))
    XCTAssertTrue(stream.inquiryDock.handleOtherTextMoveUp(), "1 行目の ↑ はドックへ戻る")
  }

  static func customPermissionPython(answerLogPath: String) -> String {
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
