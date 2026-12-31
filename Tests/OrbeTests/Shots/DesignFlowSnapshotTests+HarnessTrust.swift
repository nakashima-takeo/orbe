import AppKit
import SwiftUI
import XCTest

@testable import Orbe

extension DesignFlowSnapshotTests {
  func testHarnessTrustFlow() throws {
    for dark in [true, false] {
      let driver = HarnessTrustFlowDriver()
      let stream = driver.stream
      var clock: TimeInterval = 1_000
      stream.trustPrompt.confirmGuard.monotonicNow = { clock }
      func focused(_ view: NSView?) -> Bool {
        guard let view, let window = view.window else { return false }
        return window.firstResponder === view || window.makeFirstResponder(view)
      }
      func press(_ key: HarnessDockKey) {
        clock += 1
        stream.trustPrompt.handleKey(key, isRepeat: false)
      }
      try runInteractiveHarnessFlow(
        InteractiveFlowTarget(
          name: "harness_trust_flow", model: stream, focus: .composer,
          size: NSSize(width: 920, height: 680), dark: dark),
        root: harnessFlowStage(stream),
        steps: [
          InteractiveFlowStep(
            label: "draft",
            action: {
              stream.composer.updateDraftFromUser(DesignSceneFixtures.harnessTrustFirstInput)
            }),
          InteractiveFlowStep(
            label: "asked", action: { stream.submitComposer() },
            ready: { focused(stream.focusCoordinator.dockFocusView) }),
          InteractiveFlowStep(label: "decline_selected", action: { press(.right) }),
          InteractiveFlowStep(
            label: "declined", action: { press(.confirm) },
            ready: { focused(stream.focusCoordinator.composerTextView) }),
          InteractiveFlowStep(
            label: "save_failed",
            action: {
              driver.saveError = HarnessConfigStoreError.databaseUnavailable(
                "unable to open database file")
              stream.submitComposer()
              press(.confirm)
            },
            ready: { focused(stream.focusCoordinator.dockFocusView) }),
          InteractiveFlowStep(
            label: "trusted_and_connecting",
            action: {
              driver.saveError = nil
              press(.confirm)
            }),
        ])
    }
  }
}

@MainActor
private final class HarnessTrustFlowDriver {
  var saveError: Error?
  private var isTrusted = false
  private let target = DesignSceneFixtures.harnessTrustTarget()
  private let draft = HarnessDraftConfig(kind: .claude, model: "opus-5-6")
  private let environment = DesignSceneFixtures.harnessDraftEnvironment(
    available: Set(HarnessAgentKind.allCases))
  private lazy var body = HarnessTabBody(
    conversationId: UUID(), cwd: target.folder,
    binding: .fresh(draft: draft, environment: environment, failure: nil))

  private(set) lazy var stream: HarnessStreamModel = {
    let stream = HarnessStreamModel(
      body: body,
      actions: HarnessStreamActions(
        onSubmitFreshFirstInput: { [weak self] input in self?.connect(input) ?? false },
        onClearConnectFailure: { [weak self] in self?.body.clearConnectFailure() },
        onTrustRepository: { [weak self] _ in try self?.trust() }),
      localization: LocalizationStore(language: .ja),
      usageStore: DesignSceneFixtures.harnessPreviewUsageStore())
    body.onChange = { [weak stream] change in
      MainActor.assumeIsolated { stream?.handleBodyChange(change) }
    }
    body.acceptUnsentFirstInput = { [weak stream] text in
      MainActor.assumeIsolated {
        guard let stream else { return false }
        stream.composer.forceRestoreUnsentFirstInput(text)
        return true
      }
    }
    return stream
  }()

  private func trust() throws {
    if let saveError { throw saveError }
    isTrusted = true
  }

  private func connect(_ input: HarnessHumanInput) -> Bool {
    guard isTrusted else {
      body.failFreshConnectImmediately(
        draft: draft, environment: environment, failure: .repositoryUntrusted(target),
        pendingFirstInput: input)
      return false
    }
    body.beginConnectTask(pendingFirstInput: input) { _ in Task {} }
    return true
  }
}
