import AppKit
import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension DesignFlowSnapshotTests {
  private typealias Support = HarnessEngineTestSupport

  func testHarnessRewindFlow() throws {
    let answers = TestScratch.caseDir.appendingPathComponent("answers.json")
    try JSONEncoder().encode([
      "範囲外": "echo '抜けは 1 点あります。範囲外の値を読み込んだときの扱いを確かめていません。'"
    ]).write(to: answers)
    for dark in [true, false] {
      let connectionGate = TestScratch.caseDir.appendingPathComponent("connection-\(dark).gate")
      let registry = HarnessHubRegistry()
      defer { Support.shutdownAll(registry) }
      let stage = try HarnessWindowShotStage(
        flow: "harness_rewind_flow", size: NSSize(width: 920, height: 736), dark: dark)
      defer { stage.tearDown() }
      let body = try XCTUnwrap(stage.tab.harnessBody)
      let hub = try openRewindHub(
        in: registry, conversationId: body.conversationId.uuidString,
        adapterArguments: [
          "--context-positions", "--scripts-by-mention", answers.path,
          "--new-session-gate", connectionGate.path,
        ])
      body.attachHub(hub)
      let stream = stage.stream
      stream.focusComposer()

      let steps =
        rewindSelectionSteps(on: stage)
        + rewindSubmissionSteps(on: stage, hub: hub, connectionGate: connectionGate)
      for (index, step) in steps.enumerated() {
        step.action()
        pumpMain(until: { step.ready?() ?? true }, "\(step.label) の状態にならない")
        stage.settle()
        try stage.capture(index: index, label: step.label, dir: previewDir("flows"))
      }
    }
  }

  private func rewindSelectionSteps(on stage: HarnessWindowShotStage) -> [InteractiveFlowStep] {
    let stream = stage.stream
    let press = stage.window.sendEvent
    let escape = NSEvent.key("\u{1b}", [])
    return [
      InteractiveFlowStep(
        label: "conversation", action: { stream.scrollToBottom(in: stream.rootSessionId) },
        ready: { stream.canCompose }),
      InteractiveFlowStep(
        label: "escape_once", action: { press(escape) },
        ready: { stream.composer.armedEscape == .rewind }),
      InteractiveFlowStep(
        label: "escape_twice", action: { press(escape) },
        ready: { stream.rewindSelection?.stepsBack == 1 }),
      InteractiveFlowStep(
        label: "earlier", action: { press(.specialKey(.upArrow)) },
        ready: { stream.rewindSelection?.stepsBack == 2 }),
      InteractiveFlowStep(
        label: "earliest_of_claude", action: { press(.specialKey(.upArrow)) },
        ready: { stream.rewindSelection?.stepsBack == 3 }),
      InteractiveFlowStep(
        label: "restored", action: { press(escape) }, ready: { !stream.isRewinding }),
    ]
  }

  private func rewindSubmissionSteps(
    on stage: HarnessWindowShotStage, hub: HarnessHub, connectionGate: URL
  ) -> [InteractiveFlowStep] {
    let stream = stage.stream
    let press = stage.window.sendEvent
    let escape = NSEvent.key("\u{1b}", [])
    return [
      InteractiveFlowStep(
        label: "selected_again",
        action: {
          press(escape)
          press(escape)
          press(.specialKey(.upArrow))
        },
        ready: { stream.rewindSelection?.stepsBack == 2 }),
      InteractiveFlowStep(
        label: "edited",
        action: {
          stream.focusCoordinator.composerTextView?.insertText(
            "。範囲外の値も含めて", replacementRange: NSRange(location: NSNotFound, length: 0))
        },
        ready: { stream.composer.draft.hasSuffix("範囲外の値も含めて") }),
      InteractiveFlowStep(
        label: "submitting",
        action: {
          stream.rewindConfirmGuard.disarm()
          press(.key("\r", []))
        },
        ready: { stream.rewindSubmission != nil }),
      InteractiveFlowStep(
        label: "answered",
        action: { FileManager.default.createFile(atPath: connectionGate.path, contents: nil) },
        ready: { !stream.isRewinding && !hub.hasRunningTurn && stream.canCompose }),
    ]
  }

  private func openRewindHub(
    in registry: HarnessHubRegistry, conversationId: String, adapterArguments: [String]
  ) throws -> HarnessHub {
    let entries = DesignSceneFixtures.harnessRewindEntries(
      models: [.claude: "fake-small", .codex: "fake-large"])
    let root = HarnessSavedSession(
      id: "s1", seq: 1, kind: .codex, parentId: nil, agent: nil, agentSource: nil,
      model: "fake-large", agentSessionId: "saved-codex", entries: entries)
    let saved = HarnessSavedConversation(
      id: conversationId, cwd: TestScratch.caseDir.path,
      workspaceId: Support.defaultWorkspaceId, workspaceRootPath: TestScratch.caseDir.path,
      title: DesignSceneFixtures.harnessRewindTurns[0].prompt,
      createdAt: DesignSceneFixtures.designOpenedAt, updatedAt: DesignSceneFixtures.designOpenedAt,
      closure: nil, sessions: [root])
    return try Support.awaitMain {
      try await registry.openResumed(
        saved: saved,
        options: Support.makeResumeOptions(
          launcher: Support.fakeLauncher(
            defaultArgs: adapterArguments)))
    }
  }
}
