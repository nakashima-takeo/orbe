import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// Stash からの送信・入力欄からの保存・配信されなかった入力の戻し先を守る。
///
/// 壊れると何が起きるか: Stash を送ると書きかけの入力やその取り消し履歴が消える、稼働中に送った Stash が
/// 予約に入らず失われる、中断で戻った予約が捨てられる。
extension HarnessComposerAndInterruptTests {
  /// 稼働中に送った Stash は予約へ合流して一覧から消え、書きかけの入力欄には再代入しない。
  func testStashSendJoinsQueueAndLeavesComposerUntouched() throws {
    let env = try makeLiveStream(provider: StubHarnessContextProvider(), actions: .none)
    let (hub, body, stream) = (env.hub, env.body, env.stream)
    defer {
      body.detachForClose()
      Support.shutdown(hub)
    }
    startHangingTurn(in: hub)
    body.stash.add("後で送る")
    let item = try XCTUnwrap(body.stash.add("!say from-stash"))
    stream.composer.updateDraftFromUser("書きかけ")
    let serial = stream.composer.programmaticTextSerial

    XCTAssertTrue(stream.submit(.stash(item)))
    XCTAssertEqual(hub.queuedHumanInputs, ["!say from-stash"])
    XCTAssertEqual(body.stash.items.map(\.text), ["後で送る"])
    XCTAssertEqual(stream.composer.draft, "書きかけ")
    XCTAssertEqual(stream.composer.programmaticTextSerial, serial, "入力欄へ再代入しない")
  }

  /// 引数なし `/model` の Stash も入力欄と同じ規則で、会話へ送らずモデルポップオーバーを開いて一覧から消える。
  func testStashBareModelCommandOpensPalette() throws {
    var opened = 0
    let env = try makeLiveStream(
      provider: StubHarnessContextProvider(),
      actions: HarnessStreamActions(onOpenModelPalette: { opened += 1 }))
    defer {
      env.body.detachForClose()
      Support.shutdown(env.hub)
    }
    let item = try XCTUnwrap(env.body.stash.add("/model"))
    XCTAssertTrue(env.stream.submit(.stash(item)))
    XCTAssertEqual(opened, 1)
    XCTAssertEqual(env.body.stash.items, [])
    XCTAssertFalse(env.hub.hasRunningTurn)
  }

  /// 入力欄の文は原文のまま Stash の先頭へ移って入力欄が空になり、空白だけの入力欄では何もしない。
  func testStashComposerMovesDraftToTop() throws {
    let env = try makeLiveStream(provider: StubHarnessContextProvider(), actions: .none)
    let (body, stream) = (env.body, env.stream)
    defer {
      body.detachForClose()
      Support.shutdown(env.hub)
    }
    body.stash.add("先の文")
    stream.composer.updateDraftFromUser(" 控える文\n2 行目 ")
    stream.stashComposer()
    XCTAssertEqual(body.stash.items.map(\.text), [" 控える文\n2 行目 ", "先の文"])
    XCTAssertEqual(stream.composer.draft, "")

    stream.composer.updateDraftFromUser(" \n")
    stream.stashComposer()
    XCTAssertEqual(body.stash.items.count, 2)
    XCTAssertEqual(stream.composer.draft, " \n")
  }

  /// 中断で戻った予約は、書きかけがあれば 1 件ずつ先に送るはずだった順で Stash の上に入り、入力欄が空なら
  /// 改行でつないで入力欄へ戻る。
  func testInterruptedQueueReturnsToStashWhenComposerHasDraft() throws {
    let env = try makeLiveStream(provider: StubHarnessContextProvider(), actions: .none)
    let (hub, body, stream) = (env.hub, env.body, env.stream)
    defer {
      body.detachForClose()
      Support.shutdown(hub)
    }
    let runWithQueue = {
      self.startHangingTurn(in: hub)
      hub.submitHuman("予約 1")
      hub.submitHuman("予約 2")
    }

    body.stash.add("既存")
    runWithQueue()
    stream.composer.updateDraftFromUser("書きかけ")
    stream.interruptConversation()
    XCTAssertEqual(body.stash.items.map(\.text), ["予約 1", "予約 2", "既存"])
    XCTAssertEqual(stream.composer.draft, "書きかけ")
    pumpMain(until: { !hub.hasRunningTurn }, timeout: Support.timeout)

    stream.composer.updateDraftFromUser("")
    runWithQueue()
    stream.interruptConversation()
    XCTAssertEqual(stream.composer.draft, "予約 1\n予約 2")
    XCTAssertEqual(body.stash.items.count, 3)
  }

  /// 終わらないターンを始める。配信前に積んだ入力は予約に数えないため、ターンの開始まで待つ。
  private func startHangingTurn(in hub: HarnessHub) {
    hub.submitHuman("!hang")
    pumpMain(until: { hub.rootSession.turn != nil }, timeout: Support.timeout)
  }
}
