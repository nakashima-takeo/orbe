import AppKit
import SwiftUI
import XCTest

@testable import Orbe

extension DesignFlowSnapshotTests {
  func testHomeSend() throws {
    try runHomeSend("home_send", text: "毎朝 9 時に main の CI を見て、落ちていたら原因を調べて")
  }

  func testHomeSendLong() throws {
    let checks = [
      "毎朝 9 時に main の CI を見て、次を順に確かめて", "1. 落ちたジョブと、最初に落ちたコミット",
      "2. 同じテストが直近 7 日に落ちた回数", "3. 実行時間が前の週より延びたジョブ", "4. 警告の増えたファイル",
      "5. 依存の更新で変わった版", "6. 手元で再現するか", "7. 直し方の案と、影響する範囲",
      "結果は表にまとめて、急ぐものを先頭に置いて",
    ]
    try runHomeSend("home_send_long", text: checks.joined(separator: "\n"))
  }

  private func runHomeSend(_ name: String, text: String) throws {
    for dark in [true, false] {
      let stream = Self.homeSendModel(now: DesignSceneFixtures.designOpenedAt)
      let home = try XCTUnwrap(stream.home)
      home.heldExitElapsed = 0
      try runInteractiveHarnessFlow(
        InteractiveFlowTarget(
          name: name, model: stream, focus: .composer,
          size: NSSize(width: 1120, height: 664), dark: dark),
        root: harnessFlowStage(stream), steps: homeSendSteps(stream: stream, home: home, text: text)
      )
    }
  }

  static func homeSendModel(now: Date?) -> HarnessStreamModel {
    weak var model: HarnessStreamModel?
    let stream = DesignSceneFixtures.harnessDraftModel(
      actions: HarnessStreamActions(
        onSubmitFreshFirstInput: { input in
          guard let model, let draft = model.draftPresentation else { return false }
          var source = HarnessStreamModel.PreviewSource(
            screenMode: .stream(banner: nil), cwd: "/Users/demo/orbe", sessions: [],
            entriesBySession: [:], pendingBySession: [:], activeGroupsByParent: [:],
            inquiries: [], waitsBySession: [:])
          source.previewNow = now
          source.workingLocation = homeLocation
          source.draftPresentation = draft
          source.isFreshConnecting = true
          source.pendingFirstInput = input
          source.connectingStartedAt = DesignSceneFixtures.designOpenedAt
          model.previewSource = source
          model.reloadAll()
          model.leaveHome(sending: input, animated: true)
          return true
        },
        loadCLICommands: { _, _ in DesignSceneFixtures.harnessSampleCLICommands() },
        loadTrustedSkills: { _ in DesignSceneFixtures.harnessSampleSlashSkills() }))
    model = stream
    return homeStream(stream)
  }

  private func homeSendSteps(
    stream: HarnessStreamModel, home: HomeScreenModel, text: String
  ) -> [InteractiveFlowStep] {
    var steps = [
      InteractiveFlowStep(label: "home", action: {}),
      InteractiveFlowStep(
        label: "slash", action: { stream.composer.updateDraftFromUser("/") },
        ready: { stream.composer.slashCandidates.count > 60 }),
      InteractiveFlowStep(
        label: "typed", action: { stream.composer.updateDraftFromUser(text) }),
      InteractiveFlowStep(label: "sent_000ms", action: { stream.submitComposer() }),
    ]
    steps += [40, 80, 160, 240, 420, 500].map { milliseconds in
      InteractiveFlowStep(
        label: String(format: "sent_%03dms", milliseconds),
        action: { home.heldExitElapsed = Double(milliseconds) / 1000 })
    }
    steps.append(InteractiveFlowStep(label: "settled", action: { stream.home = nil }))
    return steps
  }
}
