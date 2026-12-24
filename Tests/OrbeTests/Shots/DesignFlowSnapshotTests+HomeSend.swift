import AppKit
import SwiftUI
import XCTest

@testable import Orbe

/// Home の画面から送って会話の画面へ移る間の姿。動きは時点を止めて撮る。
extension DesignFlowSnapshotTests {
  func testHomeSend() throws {
    for dark in [true, false] {
      let stream = Self.homeSendModel(now: DesignSceneFixtures.designOpenedAt)
      let home = try XCTUnwrap(stream.home)
      home.heldExitElapsed = 0
      try runInteractiveHarnessFlow(
        InteractiveFlowTarget(
          name: "home_send", model: stream, focus: .composer,
          size: NSSize(width: 1120, height: 664), dark: dark),
        root: harnessFlowStage(stream), steps: homeSendSteps(stream: stream, home: home))
    }
  }

  /// 送ると、接続中の会話の画面へ移る Home の画面。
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
          model.leaveHome(animated: true)
          return true
        }))
    model = stream
    return homeStream(stream)
  }

  private func homeSendSteps(
    stream: HarnessStreamModel, home: HomeScreenModel
  ) -> [InteractiveFlowStep] {
    let text = "毎朝 9 時に main の CI を見て、落ちていたら原因を調べて"
    var steps = [
      InteractiveFlowStep(label: "home", action: {}),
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
