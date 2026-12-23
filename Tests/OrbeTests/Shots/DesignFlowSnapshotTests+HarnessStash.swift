import AppKit
import SwiftUI
import XCTest

@testable import Orbe

/// 0 ターン目ドラフトの Stash の流れ（入力欄の文を保存 → 開く → 編集 → 追加 → 削除 → 送信 → 接続中に開き直す）。
extension DesignFlowSnapshotTests {
  func testHarnessStashFlow() throws {
    for dark in [true, false] {
      let driver = HarnessStashFlowDriver()
      let stream = DesignSceneFixtures.harnessDraftModel(
        stashItems: DesignSceneFixtures.harnessSampleStashItems, actions: driver.actions)
      driver.stream = stream
      try runInteractiveHarnessFlow(
        InteractiveFlowTarget(
          name: "harness_stash_flow", model: stream, focus: .composer,
          size: NSSize(width: 920, height: 680), dark: dark),
        root: HarnessStashFlowStage(stream: stream, driver: driver),
        steps: harnessStashFlowSteps(stream: stream, driver: driver))
    }
  }

  /// 既定の大きさ（800×500）のウィンドウから上端のバーを除いた高さのドラフトで、追加欄に長い文を書いたとき。
  func testHarnessStashLongAdditionFlow() throws {
    for dark in [true, false] {
      let driver = HarnessStashFlowDriver()
      let stream = DesignSceneFixtures.harnessDraftModel(
        stashItems: DesignSceneFixtures.harnessSampleStashItems, actions: driver.actions)
      driver.stream = stream
      try runInteractiveHarnessFlow(
        InteractiveFlowTarget(
          name: "harness_stash_long_addition_flow", model: stream, focus: .composer,
          size: NSSize(width: 800, height: 500 - Chrome.barHeight), dark: dark),
        root: HarnessStashFlowStage(stream: stream, driver: driver),
        steps: [
          InteractiveFlowStep(
            label: "opened", action: { stream.handleStashKey() },
            ready: { driver.anchor?.isShown ?? false }),
          InteractiveFlowStep(
            label: "adding", action: { driver.popover?.beginEditing(.add) },
            ready: { driver.popover?.editorTextView?.window != nil }),
          InteractiveFlowStep(
            label: "long_text",
            action: {
              driver.popover?.editedText = (1...14).map { "\($0). 確認する観点を 1 行で書く。" }
                .joined(separator: "\n")
            }),
        ])
    }
  }

  private func harnessStashFlowSteps(
    stream: HarnessStreamModel, driver: HarnessStashFlowDriver
  ) -> [InteractiveFlowStep] {
    [
      InteractiveFlowStep(
        label: "typed",
        action: { stream.composer.updateDraftFromUser("保存先の候補を 3 つ挙げてください。") }),
      InteractiveFlowStep(label: "saved", action: { stream.handleStashKey() }),
      InteractiveFlowStep(
        label: "opened", action: { stream.handleStashKey() },
        ready: { driver.anchor?.isShown ?? false }),
      InteractiveFlowStep(
        label: "editing",
        action: {
          driver.popover?.move(1)
          driver.popover?.openSelected()
        },
        ready: { driver.popover?.editorTextView?.window != nil }),
      InteractiveFlowStep(
        label: "edited",
        action: { driver.popover?.editedText += "\n指摘は重要度の順に並べてください。" }),
      InteractiveFlowStep(label: "edit_saved", action: { driver.popover?.commitEditing() }),
      InteractiveFlowStep(label: "adding", action: { driver.popover?.beginEditing(.add) }),
      InteractiveFlowStep(
        label: "added",
        action: {
          driver.popover?.editedText = "変更点を 3 行でまとめてください。"
          driver.popover?.submitEditing()
        }),
      InteractiveFlowStep(
        label: "deleted", action: { driver.popover?.remove(seq: 1) }),
      InteractiveFlowStep(label: "sent", action: { driver.popover?.activate() }),
      InteractiveFlowStep(
        label: "opened_while_connecting", action: { stream.handleStashKey() },
        ready: { driver.anchor?.isShown ?? false }),
    ]
  }
}

/// 撮影用の `WindowController` 役。Stash ポップオーバーを開閉し、初回送信で接続中の画面へ進める。
@MainActor
@Observable
private final class HarnessStashFlowDriver {
  private(set) var anchor: HarnessPopoverShotAnchor?
  private(set) var popover: HarnessStashPopoverModel?
  @ObservationIgnored weak var stream: HarnessStreamModel?

  var actions: HarnessStreamActions {
    HarnessStreamActions(
      onOpenStashPopover: { [weak self] in self?.open() },
      onSubmitFreshFirstInput: { [weak self] input in self?.beginConnect(input) ?? false })
  }

  private func open() {
    guard let stream else { return }
    let popover = HarnessStashPopoverModel(workspaceId: UUID(), tabId: 1, stream: stream)
    popover.onDismiss = { [weak self] in self?.close() }
    self.popover = popover
    anchor = HarnessPopoverShotAnchor(stream: stream, kind: .stash)
    popover.focus()
  }

  private func close() {
    anchor = nil
    popover = nil
    stream?.activePopoverKind = nil
    stream?.popoverAnchorHost.stopTracking()
  }

  private func beginConnect(_ input: HarnessHumanInput) -> Bool {
    guard let stream else { return false }
    var source = HarnessStreamModel.PreviewSource(
      screenMode: .stream(banner: nil), cwd: "/Users/demo/github/orbe", sessions: [],
      entriesBySession: [:], pendingBySession: [:], activeGroupsByParent: [:], inquiries: [],
      waitsBySession: [:])
    source.previewNow = DesignSceneFixtures.designOpenedAt
    source.workingLocation = DesignSceneFixtures.harnessWorkingLocation()
    source.draftPresentation = stream.draftPresentation
    source.isFreshConnecting = true
    source.pendingFirstInput = input
    source.connectingStartedAt = DesignSceneFixtures.harnessPreviewTurnStartedAt
    stream.previewSource = source
    stream.reloadAll()
    return true
  }
}

/// ハーネス画面の上に Stash ポップオーバーを本番と同じ層で重ねる（画面側の同一性を保ち焦点を失わない）。
private struct HarnessStashFlowStage: View {
  let stream: HarnessStreamModel
  let driver: HarnessStashFlowDriver

  var body: some View {
    ZStack {
      HarnessTabScreenView(model: stream)
      if let anchor = driver.anchor, let geometry = anchor.geometry, let popover = driver.popover {
        HarnessAnchoredPopoverOverlay(
          kind: anchor.kind, anchor: geometry, topSafeInset: Theme.Space.step, onDismiss: {},
          content: { HarnessStashPopoverCard(model: popover, maxHeight: $0) }
        )
        .onAppear { anchor.markShown() }
      }
    }
    .environment(\.chromeTranslucency, ChromeTranslucency())
    .environment(\.localization, LocalizationStore(language: .ja))
    .environment(\.chromeFontResolver, ChromeFontResolver())
  }
}
