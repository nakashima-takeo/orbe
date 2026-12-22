import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 稼働中の Stash の送信と、配信されなかった入力の戻し先を守る。
///
/// 壊れると何が起きるか: 稼働中に送った Stash が予約に入らず失われる、中断や停止で戻った入力が捨てられる。
extension HarnessComposerAndInterruptTests {
  /// 稼働中に送った Stash は、予約へ合流してその項目だけが一覧から消える。
  func testStashSentDuringTurnJoinsQueue() throws {
    let env = try makeLiveStream(provider: StubHarnessContextProvider(), actions: .none)
    let (hub, body, stream) = (env.hub, env.body, env.stream)
    defer {
      body.detachForClose()
      Support.shutdown(hub)
    }
    startHangingTurn(in: hub)
    body.stash.add("後で送る")
    let item = try XCTUnwrap(body.stash.add("!say from-stash"))

    XCTAssertTrue(stream.submit(.stash(item)))
    XCTAssertEqual(hub.queuedHumanInputs, ["!say from-stash"])
    XCTAssertTrue(stream.queuesHumanInput, "画面も送信先を予約と示す")
    XCTAssertEqual(body.stash.items.map(\.text), ["後で送る"])
  }

  /// 中断で戻った予約は、書きかけがあれば 1 件ずつ Stash の一覧の上に、先に送るはずだった順で入り、入力欄が
  /// 空なら改行でつないで入力欄へ戻る。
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

  /// フォールバックの全候補が使えず、配信前に止まって戻った入力も、書きかけがあれば捨てずに Stash へ入れる。
  func testInputReturnedByExhaustedStopGoesToStashWhenComposerHasDraft() throws {
    let env = try makeLiveStream(provider: StubHarnessContextProvider(), actions: .none)
    let (hub, body, stream) = (env.hub, env.body, env.stream)
    defer {
      body.detachForClose()
      Support.shutdown(hub)
    }
    let world = HarnessFallbackWorld(chain: [Support.fake(.claude)])
    world.availableAdapters = []
    world.install(on: hub)
    stream.composer.updateDraftFromUser("書きかけ")

    hub.submitHuman("!say 送れない入力")
    pumpMain(until: { hub.rootExhaustedStopBanner != nil }, timeout: Support.timeout, "配信前に止まる")
    XCTAssertEqual(body.stash.items.map(\.text), ["!say 送れない入力"])
    XCTAssertEqual(stream.composer.draft, "書きかけ")
  }

  /// 終わらないターンを始める。配信前に積んだ入力は予約に数えないため、ターンの開始まで待つ。
  private func startHangingTurn(in hub: HarnessHub) {
    hub.submitHuman("!hang")
    pumpMain(until: { hub.rootSession.turn != nil }, timeout: Support.timeout)
  }
}
