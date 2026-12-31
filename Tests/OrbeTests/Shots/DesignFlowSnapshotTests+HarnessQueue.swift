import AppKit
import SwiftUI
import XCTest

@testable import Orbe

extension DesignFlowSnapshotTests {
  func testHarnessQueueFlow() throws {
    for dark in [true, false] {
      let driver = HarnessQueueFlowDriver()
      let stream = DesignSceneFixtures.harnessQueueModel(
        DesignSceneFixtures.harnessQueueTexts.map { HarnessQueuedInput($0) },
        actions: driver.actions)
      driver.stream = stream
      try runInteractiveHarnessFlow(
        InteractiveFlowTarget(
          name: "harness_queue_flow", model: stream, focus: .composer,
          size: NSSize(width: 920, height: 520), dark: dark),
        root: HarnessQueueFlowStage(stream: stream, driver: driver),
        steps: harnessQueueFlowSteps(stream: stream, driver: driver))
    }
  }

  private func harnessQueueFlowSteps(
    stream: HarnessStreamModel, driver: HarnessQueueFlowDriver
  ) -> [InteractiveFlowStep] {
    let isOpen = { driver.anchor?.isShown ?? false }
    let open = { _ = stream.handleComposerMoveCommand(.moveRight) }
    return [
      InteractiveFlowStep(label: "empty", action: {}),
      InteractiveFlowStep(
        label: "typed", action: { stream.composer.updateDraftFromUser("やっぱり A 案で進めて") }),
      InteractiveFlowStep(
        label: "cleared", action: { stream.composer.updateDraftFromUser("") }),
      InteractiveFlowStep(
        label: "sent_by_return",
        action: { driver.accept(stream.nextSendableQueuedInput) }),
      InteractiveFlowStep(label: "opened", action: open, ready: isOpen),
      InteractiveFlowStep(label: "selected", action: { driver.popover?.move(1) }),
      InteractiveFlowStep(
        label: "sent_from_list",
        action: {
          let selected = stream.queuedHumanInputs.first { $0.id == driver.popover?.selectedId }
          driver.popover?.activate()
          driver.accept(selected)
        }),
      InteractiveFlowStep(label: "reopened", action: open, ready: isOpen),
      InteractiveFlowStep(label: "closed", action: { driver.popover?.onDismiss?() }),
    ]
  }
}

@MainActor
@Observable
private final class HarnessQueueFlowDriver {
  private(set) var anchor: HarnessPopoverShotAnchor?
  private(set) var popover: HarnessQueuePopoverModel?
  @ObservationIgnored weak var stream: HarnessStreamModel?

  var actions: HarnessStreamActions {
    HarnessStreamActions(onOpenQueuePopover: { [weak self] in self?.open() })
  }

  func accept(_ input: HarnessQueuedInput?) {
    guard let input, let stream, var source = stream.previewSource else { return }
    source.queuedHumanInputs.removeAll { $0.id == input.id }
    source.entriesBySession["s1", default: []].append(
      DesignSceneFixtures.harnessQueueHumanEntry(input.shown))
    stream.previewSource = source
    stream.reloadAll()
  }

  private func open() {
    guard let stream,
      let popover = HarnessQueuePopoverModel(workspaceId: UUID(), tabId: 1, stream: stream)
    else { return }
    popover.onDismiss = { [weak self] in self?.close() }
    self.popover = popover
    anchor = HarnessPopoverShotAnchor(stream: stream, kind: .queue)
    popover.focus()
  }

  private func close() {
    anchor = nil
    popover = nil
    stream?.activePopoverKind = nil
    stream?.popoverAnchorHost.stopTracking()
    let composer = stream?.focusCoordinator.composerTextView
    composer?.window?.makeFirstResponder(composer)
  }
}

private struct HarnessQueueFlowStage: View {
  let stream: HarnessStreamModel
  let driver: HarnessQueueFlowDriver

  var body: some View {
    ZStack {
      HarnessTabScreenView(model: stream)
      if let anchor = driver.anchor, let geometry = anchor.geometry, let popover = driver.popover {
        HarnessAnchoredPopoverOverlay(
          kind: anchor.kind, anchor: geometry, topSafeInset: Theme.Space.step, onDismiss: {},
          content: { HarnessQueuePopoverCard(model: popover, maxHeight: $0) }
        )
        .onAppear { anchor.markShown() }
      }
    }
    .environment(\.chromeTranslucency, ChromeTranslucency())
    .environment(\.localization, LocalizationStore(language: .ja))
    .environment(\.chromeFontResolver, ChromeFontResolver())
  }
}
