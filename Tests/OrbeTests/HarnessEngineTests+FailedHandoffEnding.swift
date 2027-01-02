import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessEngineTests {
  private typealias Support = HarnessEngineTestSupport

  private enum AfterFailure: CaseIterable {
    case childRunning
    case questionOpen
    case commandRunning
    case reconnecting
  }

  private enum CodexLaunch {
    case failing
    case stalling
    case working
  }

  func testStoppingAfterAFailedHandoffAbandonsTheWorkWhileQuittingKeepsIt() throws {
    let store = HarnessConversationStore.open()
    defer { store.close() }
    let registry = HarnessHubRegistry(store: store)
    defer { Support.shutdownAll(registry) }

    for situation in AfterFailure.allCases {
      for stops in [true, false] {
        let label = "\(situation) 停止: \(stops)"
        var codexLaunch = CodexLaunch.failing
        let working = Support.fakeLauncher(defaultArgs: ["--steering"])
        let stalling = Support.fakeLauncher(defaultArgs: ["--no-connect"])
        let launcher: HarnessAdapterLauncher = { kind in
          switch kind == .codex ? codexLaunch : .working {
          case .failing: throw HarnessHubError.invalidConversationId("launcher")
          case .stalling: try await stalling(kind)
          case .working: try await working(kind)
          }
        }
        let provider = StubHarnessContextProvider()
        provider.registerAgent(.init(identity: .init(name: "worker", source: .user)))
        let id = UUID().uuidString
        let hub = try Support.awaitMain {
          try await registry.openNew(
            Support.makeOptions(
              conversationId: id, model: "fake-small", launcher: launcher,
              contextProvider: provider))
        }
        let request = try failHandoff(in: hub, before: situation)
        codexLaunch = .stalling
        try reach(situation, in: hub)

        if stops {
          hub.interrupt()
          pumpMain(until: { !hub.hasRunningTurn }, timeout: Support.timeout, "\(label): 停止")
        }
        let notices = noticeTexts(hub)
        Support.awaitMainVoid { await registry.shutdown(conversationId: id) }
        let reopened = try Support.awaitMain {
          try await registry.openResumed(
            conversationId: id, options: Support.makeResumeOptions(launcher: launcher))
        }

        let restored = noticeTexts(reopened)
        let continuation = "以下の依頼の残りを続けてください。\n\n[利用者] \(request)"
        XCTAssertEqual(
          restored.filter { $0.hasSuffix(continuation) }.count, stops ? 0 : 1,
          "\(label): \(restored)")
        if stops {
          XCTAssertEqual(
            notices, ["[Orbe] 利用者の中断により、その時点で未完了だった処理と待機は終了しました。"], label)
          XCTAssertEqual(restored, notices, "\(label): 開き直しても同じ")
        }
      }
    }
  }

  private func failHandoff(in hub: HarnessHub, before situation: AfterFailure) throws -> String {
    let gate = TestScratch.caseDir.appendingPathComponent("finish-\(UUID().uuidString)").path
    let work =
      switch situation {
      case .childRunning:
        try Support.toolLine(
          "Agent", ["agent": "worker", "group": "g1", "prompt": "!permission gate-child"])
      case .questionOpen: try Support.questionLine()
      case .commandRunning, .reconnecting: "!say 前半"
      }
    let request = "\(work)\n!await-file \(gate)"
    Support.startSteerableTurn(request, in: hub)
    if situation == .childRunning || situation == .questionOpen {
      pumpMain(
        until: { !hub.inquiries.isEmpty }, timeout: Support.timeout, "\(situation): 確認か質問")
    }
    _ = try Support.awaitMain {
      await hub.handoffRoot(to: .codex, model: .explicit("fake-large"), origin: .manual)
    }
    try Support.queueAndSendNow("!say 返事", in: hub)
    try Data().write(to: URL(fileURLWithPath: gate))
    Support.waitForOutcomes(in: hub, atLeast: 1)
    XCTAssertNotNil(hub.nextTurnModel?.failureText, "\(situation)")
    return request
  }

  private func reach(_ situation: AfterFailure, in hub: HarnessHub) throws {
    switch situation {
    case .childRunning, .questionOpen:
      XCTAssertEqual(hub.inquiries.count, 1, "\(situation)")
    case .commandRunning:
      _ = try Support.awaitMain { await hub.setModel("fake-small", origin: .manual) }
      Support.startSteerableTurn("/compact\n!hang", in: hub)
    case .reconnecting:
      hub.submitHuman("!say 返事")
      pumpMain(
        until: { hub.isParentHandoffInProgress }, timeout: Support.timeout, "選んだモデルへの接続")
    }
  }

  private func noticeTexts(_ hub: HarnessHub) -> [String] {
    hub.rootSession.inbox.map(\.delivery).filter { $0.kind == .notice }.map(\.text)
  }
}
