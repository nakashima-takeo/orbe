import AppKit
import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessComposerAndInterruptTests {
  func testSubmitComposerUnifiesBareModelToPaletteRoutesArgsToHubAndReturnsToRootSession() throws {
    let provider = StubHarnessContextProvider()
    provider.registerAgent(.init(identity: .init(name: "worker", source: .user)))
    var paletteOpened = 0
    let env = try makeLiveStream(
      provider: provider, actions: HarnessStreamActions(onOpenModelPalette: { paletteOpened += 1 }))
    let (hub, body, stream) = (env.hub, env.body, env.stream)
    defer {
      body.detachForClose()
      Support.shutdown(hub)
    }

    stream.composer.updateDraftFromUser("  /model \n")
    stream.submitComposer()
    XCTAssertEqual(paletteOpened, 1, "引数なし /model はパレットへ一本化する")
    XCTAssertEqual(stream.composer.draft, "")
    let listedEntries = hub.entries(forSession: "s1").filter {
      if case .model(let entry) = $0 { return entry.result == .listed }
      return false
    }
    XCTAssertTrue(listedEntries.isEmpty, "引数なし /model で一覧ログを残さない")

    stream.composer.updateDraftFromUser("/model fake-large")
    stream.submitComposer()
    XCTAssertEqual(paletteOpened, 1)
    pumpMain(
      until: { hub.sessionSnapshot(id: "s1")?.model == "fake-large" },
      timeout: Support.timeout, "/model <id> でモデルが切り替わる")

    let outcomesBefore = Support.outcomeCount(in: hub, sessionId: "s1")
    hub.submitHuman(try Support.toolLine("Agent", ["agent": "worker", "prompt": "!say child-hi"]))
    Support.waitForOutcomes(in: hub, sessionId: "s1", atLeast: outcomesBefore + 2)
    pumpMain(
      until: { stream.sessions.contains { $0.id == "s2" } && !hub.hasRunningTurn },
      timeout: Support.timeout)
    stream.inspectSession("s2")
    XCTAssertEqual(stream.inspectedSessionId, "s2")

    let outcomesBeforeSubmit = Support.outcomeCount(in: hub, sessionId: "s1")
    stream.composer.updateDraftFromUser("!say from-child-view")
    stream.submitComposer()
    XCTAssertNil(stream.inspectedSessionId, "送信時は親 s1 へ閲覧復帰する")
    Support.waitForOutcomes(in: hub, sessionId: "s1", atLeast: outcomesBeforeSubmit + 1)
    XCTAssertTrue(Support.messages(in: hub, sessionId: "s1").contains("from-child-view"))
  }

  func testSendNowIsOfferedOnlyWhileRunningTurnAcceptsIt() throws {
    let env = try makeLiveStream(actions: .none, kind: .agy)
    let (hub, body, stream) = (env.hub, env.body, env.stream)
    var finishVerification: CheckedContinuation<Void, Never>?
    hub.agyQuotaVerifier = { _ in
      await withCheckedContinuation { finishVerification = $0 }
      return .inconclusive
    }
    defer {
      finishVerification?.resume()
      body.detachForClose()
      Support.shutdown(hub)
    }
    Support.startSteerableTurn(
      "!permission gate\n" + #"!say-json "\n⚠ Quota exceeded.""#, in: hub)
    let inquiry = try Support.waitForPermission(in: hub, title: "gate")
    hub.submitHuman("予約")
    let queued = try XCTUnwrap(stream.queuedHumanInputs.first)
    XCTAssertTrue(stream.canSendNow(queued))

    try hub.answer(inquiryId: inquiry.id, with: .permission(optionId: "allow"))
    pumpMain(
      until: { finishVerification != nil }, timeout: Support.timeout, "応答の後に利用枠の確認が始まる")
    nextTurn()

    XCTAssertFalse(hub.acceptsSteering)
    XCTExpectFailure("現状: 応答の後、agy の利用枠を確認し終えるまで、送れない「今すぐ送る」が画面に残る") {
      XCTAssertFalse(stream.canSendNow(queued))
    }
  }

  func testConversationInterruptGuardsEscTimeoutCtrlCSelectionAndRecoveredShownRestore() throws {
    let provider = StubHarnessContextProvider()
    provider.skills["greet"] = .init(
      name: "greet", directory: "/skills/greet", body: "!say expanded-secret-body")
    let env = try makeLiveStream(provider: provider, actions: .none)
    let (hub, body, stream) = (env.hub, env.body, env.stream)
    defer {
      body.detachForClose()
      Support.shutdown(hub)
    }
    let window = OrbeWindowFake()
    let host = HarnessTabHostView()
    host.streamModel = stream
    window.contentView = host
    let composerField = MessageTextView(
      metrics: .init(
        font: .systemFont(ofSize: 13), height: 22, lineHeight: 22, leading: 0, trailing: 0))
    host.addSubview(composerField)
    stream.focusCoordinator.registerComposer(composerField)
    window.makeFirstResponder(composerField)
    stream.focusCoordinator.sync(firstResponder: composerField)
    stream.composer.interruptArmDuration = 0.08
    defer { window.contentView = nil }

    let esc = NSEvent.key("\u{1b}", [])
    let ctrlC = NSEvent.key("c", .control)

    XCTAssertTrue(stream.handleLocalKeyDown(esc))
    XCTAssertFalse(stream.composer.isInterruptArmed)
    XCTAssertFalse(stream.handleLocalKeyDown(ctrlC))

    try verifyInquiryWaitingEscapeModelGuardAndCtrlCInterrupt(
      hub: hub, stream: stream, composerField: composerField, esc: esc, ctrlC: ctrlC)

    try verifyEscTimeoutCtrlCSelectionAndNonEmptyDraftPreservation(
      hub: hub, stream: stream, composerField: composerField)

    try verifyAskUserWaitingInterruptAndComposingRestoreGuard(
      hub: hub, stream: stream, composerField: composerField)
  }

  private func verifyInquiryWaitingEscapeModelGuardAndCtrlCInterrupt(
    hub: HarnessHub,
    stream: HarnessStreamModel,
    composerField: MessageTextView,
    esc: NSEvent,
    ctrlC: NSEvent
  ) throws {
    hub.submitHuman("!permission gate-stop")
    _ = try Support.waitForPermission(in: hub, title: "gate-stop", sessionId: "s1")
    pumpMain(until: { stream.inquiries.first?.isPermission == true })

    composerField.string = ""
    composerField.setSelectedRange(NSRange(location: 0, length: 0))
    composerField.window?.makeFirstResponder(composerField)
    stream.focusCoordinator.sync(firstResponder: composerField)
    XCTAssertTrue(stream.handleLocalKeyDown(esc))
    XCTAssertFalse(stream.composer.isInterruptArmed, "確認待ち中の最小入力欄では Esc で中断アームしない")
    XCTAssertTrue(stream.handleLocalKeyDown(esc))
    XCTAssertEqual(hub.inquiries.count, 1)

    for command in ["/model", "/model fake-large"] {
      stream.composer.updateDraftFromUser(command)
      stream.submitComposer()
      XCTAssertEqual(stream.composer.draft, command, "確認待ち中の \(command) 送信は抑止して下書きを保つ")
      XCTAssertEqual(hub.queuedHumanInputs, [], "確認待ち中の \(command) 送信を hub.submitHuman へ流さない")
    }

    composerField.string = "sel"
    composerField.setSelectedRange(NSRange(location: 0, length: 3))
    XCTAssertFalse(stream.handleLocalKeyDown(ctrlC), "選択中 ⌃C は確認待ち中でも素通し")
    XCTAssertEqual(hub.inquiries.count, 1)

    hub.submitHuman("/greet raw-args")
    XCTAssertEqual(stream.queuedHumanInputs.map(\.shown), ["/greet raw-args"])
    composerField.string = ""
    composerField.setSelectedRange(NSRange(location: 0, length: 0))
    stream.composer.updateDraftFromUser("")
    XCTAssertTrue(stream.handleLocalKeyDown(ctrlC), "確認待ち中も非選択 ⌃C で一括中断する")
    XCTAssertEqual(
      stream.composer.draft, "/greet raw-args",
      "展開済みプロンプトではなく利用者の入力原文 shown が空入力欄へ自動復元される")
    pumpMain(until: { !hub.hasRunningTurn && hub.inquiries.isEmpty }, timeout: Support.timeout)
    stream.composer.updateDraftFromUser("")
  }

  private func verifyEscTimeoutCtrlCSelectionAndNonEmptyDraftPreservation(
    hub: HarnessHub,
    stream: HarnessStreamModel,
    composerField: MessageTextView
  ) throws {
    let esc = NSEvent.key("\u{1b}", [])
    let escRepeat = NSEvent.key("\u{1b}", [], isRepeat: true)
    let ctrlC = NSEvent.key("c", .control)
    hub.submitHuman("!hang")
    pumpMain(
      until: {
        hub.hasRunningTurn && hub.sessionSnapshot(id: "s1")?.state == .working
          && !hub.entries(forSession: "s1").isEmpty
      },
      timeout: Support.timeout)

    stream.composer.updateDraftFromUser("/")
    XCTAssertTrue(stream.composer.isSlashPopupOpen)
    XCTAssertFalse(stream.handleLocalKeyDown(ctrlC), "補完展開中は ⌃C で中断しない")
    XCTAssertTrue(stream.handleLocalKeyDown(esc))
    XCTAssertFalse(stream.composer.isSlashPopupOpen, "補完展開中の Esc は補完を閉じる")
    XCTAssertFalse(stream.composer.isInterruptArmed, "補完閉鎖の Esc で中断アームしない")
    stream.composer.updateDraftFromUser("")

    XCTAssertTrue(stream.handleLocalKeyDown(escRepeat))
    XCTAssertFalse(stream.composer.isInterruptArmed)
    XCTAssertTrue(stream.handleLocalKeyDown(esc))
    XCTAssertTrue(stream.composer.isInterruptArmed)
    pumpMain(until: { !stream.composer.isInterruptArmed }, "タイムアウトで自動解除される")
    XCTAssertTrue(hub.hasRunningTurn, "1 打目のみでは中断されない")

    composerField.string = "keep-my-draft"
    composerField.setSelectedRange(NSRange(location: 0, length: 4))
    stream.composer.updateDraftFromUser("keep-my-draft")
    XCTAssertFalse(stream.handleLocalKeyDown(ctrlC), "テキスト選択中の ⌃C は中断しない")
    XCTAssertTrue(hub.hasRunningTurn)

    hub.submitHuman("queued-will-not-overwrite")
    composerField.setSelectedRange(NSRange(location: 13, length: 0))
    XCTAssertTrue(stream.handleLocalKeyDown(esc))
    XCTAssertTrue(stream.composer.isInterruptArmed)
    XCTAssertTrue(stream.handleLocalKeyDown(esc))
    pumpMain(until: { !hub.hasRunningTurn }, timeout: Support.timeout, "期限内 2 打目 Esc で中断")
    XCTAssertEqual(
      stream.composer.draft, "keep-my-draft", "入力欄が非空のときは回収文で上書きしない")

    stream.composer.updateDraftFromUser("")
    composerField.string = ""
    composerField.setSelectedRange(NSRange(location: 0, length: 0))
    hub.submitHuman("!hang")
    pumpMain(until: { hub.hasRunningTurn }, timeout: Support.timeout)
    XCTAssertTrue(stream.handleLocalKeyDown(ctrlC), "非選択・ドック非展開・稼働中の ⌃C で即中断")
    pumpMain(until: { !hub.hasRunningTurn }, timeout: Support.timeout)
  }

  private func verifyAskUserWaitingInterruptAndComposingRestoreGuard(
    hub: HarnessHub,
    stream: HarnessStreamModel,
    composerField: MessageTextView
  ) throws {
    stream.composer.updateDraftFromUser("")
    stream.composer.setComposing(true)
    XCTAssertFalse(stream.composer.restoreRecoveredInput("should-not-overwrite"))
    XCTAssertEqual(stream.composer.draft, "", "IME 変換中の空欄は回収文で上書きしない")
    stream.composer.setComposing(false)
    XCTAssertTrue(stream.composer.restoreRecoveredInput("restored-when-idle"))
    XCTAssertEqual(stream.composer.draft, "restored-when-idle")
    stream.composer.updateDraftFromUser("")

    let askLine = try Support.toolLine(
      "AskUserQuestion",
      [
        "questions": [
          [
            "question": "中断テスト", "header": "確認",
            "options": [["label": "A", "description": ""]], "multiSelect": false,
          ]
        ]
      ])
    hub.submitHuman(askLine)
    pumpMain(
      until: {
        stream.inquiries.count == 1 && !hub.hasRunningTurn
          && hub.sessionSnapshot(id: "s1")?.state == .waitingUser
      },
      timeout: Support.timeout, "AskUserQuestion 待ちへ到達")
    let modelBefore = hub.sessionSnapshot(id: "s1")?.model
    stream.composer.updateDraftFromUser("/model fake-large")
    stream.submitComposer()
    nextTurn()
    XCTAssertEqual(stream.composer.draft, "/model fake-large", "質問待ち中の /model <id> も抑止する")
    XCTAssertEqual(
      hub.sessionSnapshot(id: "s1")?.model, modelBefore,
      "親ターン待機中の質問待ちでも /model <id> で即モデル切替されない")

    XCTAssertFalse(stream.hasRunningTurn)
    XCTAssertFalse(stream.canInterrupt, "質問待ち（非稼働ターン）では Esc 2 回中断の対象外")
    XCTAssertTrue(stream.canStop, "質問待ち中は canStop が成立する")
    stream.composer.updateDraftFromUser("")
    composerField.string = ""
    composerField.setSelectedRange(NSRange(location: 0, length: 0))
    composerField.window?.makeFirstResponder(composerField)
    stream.focusCoordinator.sync(firstResponder: composerField)
    XCTAssertTrue(
      stream.handleLocalKeyDown(NSEvent.key("c", .control)),
      "AskUserQuestion 待ち中でも非選択 ⌃C で一括中断する")
    pumpMain(until: { hub.inquiries.isEmpty && stream.inquiries.isEmpty }, timeout: Support.timeout)
  }
}
