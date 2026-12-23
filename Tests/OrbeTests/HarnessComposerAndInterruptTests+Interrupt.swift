import AppKit
import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 引数なし `/model` 直接送信のパレット一本化、子閲覧からの親送信復帰、
/// および会話中断（確認待ち最小入力欄の `Esc` 無動作・`/model` 抑止・`Esc` 2 回連打タイムアウト・
/// 非選択限定 `⌃C`・未配信 `shown` の空入力欄限定自動復元）を守る。
extension HarnessComposerAndInterruptTests {
  /// 引数なし `/model` の直接送信はトランスクリプトを汚さず `model` パレットを開き、
  /// `/model <id>` はエンジンへ委譲、子閲覧中の通常送信は親 `s1` へ届き閲覧も親へ戻る。
  func testSubmitComposerUnifiesBareModelToPaletteRoutesArgsToHubAndReturnsToRootSession() throws {
    let provider = StubHarnessContextProvider()
    provider.registerRole(.init(identity: .init(name: "worker", source: .user)))
    var paletteOpened = 0
    let env = try makeLiveStream(
      provider: provider, actions: HarnessStreamActions(onOpenModelPalette: { paletteOpened += 1 }))
    let (hub, body, stream) = (env.hub, env.body, env.stream)
    defer {
      body.detachForClose()
      Support.shutdown(hub)
    }

    // 1. 引数なし /model（空白含む）→ パレット起動、hub に .model(.listed) を残さない。
    stream.composer.updateDraftFromUser("  /model \n")
    stream.submitComposer()
    XCTAssertEqual(paletteOpened, 1, "引数なし /model はパレットへ一本化する")
    XCTAssertEqual(stream.composer.draft, "")
    let listedEntries = hub.entries(forSession: "s1").filter {
      if case .model(let entry) = $0 { return entry.result == .listed }
      return false
    }
    XCTAssertTrue(listedEntries.isEmpty, "引数なし /model で一覧ログを残さない")

    // 2. 引数あり /model fake-large → エンジン側のモデル切替を実行。
    stream.composer.updateDraftFromUser("/model fake-large")
    stream.submitComposer()
    XCTAssertEqual(paletteOpened, 1)
    pumpMain(
      until: { hub.sessionSnapshot(id: "s1")?.model == "fake-large" },
      timeout: Support.timeout, "/model <id> でモデルが切り替わる")

    // 3. 子セッション s2 閲覧中に通常送信 → 親 s1 へ届き閲覧先も親へ復帰。
    let outcomesBefore = Support.outcomeCount(in: hub, sessionId: "s1")
    hub.submitHuman(try Support.toolLine("Agent", ["role": "worker", "prompt": "!say child-hi"]))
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

  /// 会話中断の条件（確認待ち最小入力欄の `Esc` 無動作・`/model` 抑止・`Esc` 2 回連打タイムアウト・
  /// リピート抑止・非選択限定 `⌃C`）および中断回収 `shown` の空入力欄限定自動復元を守る。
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
    window.contentView = body.hostView
    let composerField = MessageTextView(
      metrics: .init(
        font: .systemFont(ofSize: 13), height: 22, lineHeight: 22, leading: 0, trailing: 0))
    body.hostView.addSubview(composerField)
    stream.focusCoordinator.registerComposer(composerField)
    window.makeFirstResponder(composerField)
    stream.focusCoordinator.sync(firstResponder: composerField)
    stream.composer.interruptArmDuration = 0.08
    defer { window.contentView = nil }

    let esc = NSEvent.key("\u{1b}", [])
    let ctrlC = NSEvent.key("c", .control)

    // 1. アイドル（非稼働）では Esc も ⌃C も中断アームしない。
    XCTAssertTrue(stream.handleLocalKeyDown(esc))
    XCTAssertFalse(stream.composer.isInterruptArmed)
    XCTAssertFalse(stream.handleLocalKeyDown(ctrlC))

    // 2. 確認待ち中（permission 待ち）: 最小入力欄の Esc は無動作・/model 単独送信は抑止、非選択 ⌃C は一括中断＋shown 復元。
    try verifyInquiryWaitingEscapeModelGuardAndCtrlCInterrupt(
      hub: hub, stream: stream, composerField: composerField, esc: esc, ctrlC: ctrlC)

    // 3. 補完・ドック非展開かつ稼働中（!hang）: Esc タイムアウト・選択中 ⌃C 抑止・非空欄非上書き復元。
    try verifyEscTimeoutCtrlCSelectionAndNonEmptyDraftPreservation(
      hub: hub, stream: stream, composerField: composerField)

    // 4. AskUserQuestion 待ち中（hasRunningTurn == false）でも /model <id> 抑止・canStop／⌃C 中断が効く。
    //    また空欄 IME 変換中は restoreRecoveredInput が上書きしない。
    try verifyAskUserWaitingInterruptAndComposingRestoreGuard(
      hub: hub, stream: stream, composerField: composerField)
  }

  // MARK: - Helpers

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

    // 確認待ち中の最小入力欄での Esc は無動作（中断アーム・拒否・離脱を行わない）。
    composerField.string = ""
    composerField.setSelectedRange(NSRange(location: 0, length: 0))
    composerField.window?.makeFirstResponder(composerField)
    stream.focusCoordinator.sync(firstResponder: composerField)
    XCTAssertTrue(stream.handleLocalKeyDown(esc))
    XCTAssertFalse(stream.composer.isInterruptArmed, "確認待ち中の最小入力欄では Esc で中断アームしない")
    XCTAssertTrue(stream.handleLocalKeyDown(esc))
    XCTAssertEqual(hub.inquiries.count, 1)

    // 確認待ち中の /model 単独および /model <id> 送信は抑止され、hub へ流さず下書きも消さない。
    for command in ["/model", "/model fake-large"] {
      stream.composer.updateDraftFromUser(command)
      stream.submitComposer()
      XCTAssertEqual(stream.composer.draft, command, "確認待ち中の \(command) 送信は抑止して下書きを保つ")
      XCTAssertEqual(hub.queuedHumanInputs, [], "確認待ち中の \(command) 送信を hub.submitHuman へ流さない")
    }

    // 選択中 ⌃C は素通し、非選択 ⌃C は確認待ち中でも一括中断し空欄へ shown 原文を自動復元する。
    composerField.string = "sel"
    composerField.setSelectedRange(NSRange(location: 0, length: 3))
    XCTAssertFalse(stream.handleLocalKeyDown(ctrlC), "選択中 ⌃C は確認待ち中でも素通し")
    XCTAssertEqual(hub.inquiries.count, 1)

    hub.submitHuman("/greet raw-args")
    XCTAssertEqual(stream.queuedHumanInputs, ["/greet raw-args"])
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

    // 補完展開中の Esc は補完閉鎖のみで中断アームしない、⌃C も中断しない。
    stream.composer.updateDraftFromUser("/")
    XCTAssertTrue(stream.composer.isSlashPopupOpen)
    XCTAssertFalse(stream.handleLocalKeyDown(ctrlC), "補完展開中は ⌃C で中断しない")
    XCTAssertTrue(stream.handleLocalKeyDown(esc))
    XCTAssertFalse(stream.composer.isSlashPopupOpen, "補完展開中の Esc は補完を閉じる")
    XCTAssertFalse(stream.composer.isInterruptArmed, "補完閉鎖の Esc で中断アームしない")
    stream.composer.updateDraftFromUser("")

    // Esc キーリピート無視 → 1 打目でアーム → タイムアウトで自動解除。
    XCTAssertTrue(stream.handleLocalKeyDown(escRepeat))
    XCTAssertFalse(stream.composer.isInterruptArmed)
    XCTAssertTrue(stream.handleLocalKeyDown(esc))
    XCTAssertTrue(stream.composer.isInterruptArmed)
    pumpMain(until: { !stream.composer.isInterruptArmed }, "タイムアウトで自動解除される")
    XCTAssertTrue(hub.hasRunningTurn, "1 打目のみでは中断されない")

    // テキスト選択中の ⌃C は中断しない。
    composerField.string = "keep-my-draft"
    composerField.setSelectedRange(NSRange(location: 0, length: 4))
    stream.composer.updateDraftFromUser("keep-my-draft")
    XCTAssertFalse(stream.handleLocalKeyDown(ctrlC), "テキスト選択中の ⌃C は中断しない")
    XCTAssertTrue(hub.hasRunningTurn)

    // 未配信入力を積んだ状態で非選択 Esc 2 連打 → 中断実行、既存下書きは上書きしない。
    hub.submitHuman("queued-will-not-overwrite")
    composerField.setSelectedRange(NSRange(location: 13, length: 0))
    XCTAssertTrue(stream.handleLocalKeyDown(esc))
    XCTAssertTrue(stream.composer.isInterruptArmed)
    XCTAssertTrue(stream.handleLocalKeyDown(esc))
    pumpMain(until: { !hub.hasRunningTurn }, timeout: Support.timeout, "期限内 2 打目 Esc で中断")
    XCTAssertEqual(
      stream.composer.draft, "keep-my-draft", "入力欄が非空のときは回収文で上書きしない")

    // 非選択 ⌃C 単発でも中断できる（対の検証）。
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
    // 空欄でも IME 変換中（isComposing == true）は回収文で上書きしない。
    stream.composer.updateDraftFromUser("")
    stream.composer.setComposing(true)
    XCTAssertFalse(stream.composer.restoreRecoveredInput("should-not-overwrite"))
    XCTAssertEqual(stream.composer.draft, "", "IME 変換中の空欄は回収文で上書きしない")
    stream.composer.setComposing(false)
    XCTAssertTrue(stream.composer.restoreRecoveredInput("restored-when-idle"))
    XCTAssertEqual(stream.composer.draft, "restored-when-idle")
    stream.composer.updateDraftFromUser("")

    // AskUserQuestion 待ち（非ターン .waitingUser）: /model <id> 抑止と canStop 経由の ⌃C 一括中断。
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
