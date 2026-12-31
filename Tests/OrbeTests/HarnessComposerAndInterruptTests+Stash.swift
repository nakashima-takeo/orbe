import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessComposerAndInterruptTests {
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
    XCTAssertEqual(hub.queuedHumanInputs.map(\.shown), ["!say from-stash"])
    XCTAssertTrue(stream.queuesHumanInput, "画面も送信先を予約と示す")
    XCTAssertEqual(body.stash.items.map(\.text), ["後で送る"])
  }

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

  private func startHangingTurn(in hub: HarnessHub) {
    hub.submitHuman("!hang")
    pumpMain(until: { hub.rootSession.turn != nil }, timeout: Support.timeout)
  }
}
