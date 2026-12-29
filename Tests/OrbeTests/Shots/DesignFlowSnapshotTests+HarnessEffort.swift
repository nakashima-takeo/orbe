import AppKit
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

extension DesignFlowSnapshotTests {
  func testHarnessEffortFlow() throws {
    let scene = try HarnessEffortScene()
    let palette = scene.makePalette()
    let anchor = HarnessPopoverShotAnchor(stream: scene.stream, kind: .model)
    try flow(
      "harness_effort_flow", size: NSSize(width: 920, height: 680),
      render: {
        HarnessPopoverShotStage(stream: scene.stream, anchor: anchor) {
          HarnessModelPopoverCard(model: palette, maxHeight: $0)
        }
      },
      until: { anchor.isShown }, appearances: [true, false],
      steps: [
        ("open", {}),
        ("claude_efforts", { palette.openEfforts() }),
        ("move", { palette.move(1) }),
        ("saved", { palette.activate() }),
        ("unset", { palette.move(1) }),
        ("no_effort", { palette.move(2) }),
        ("codex", { palette.move(1) }),
        (
          "codex_efforts",
          {
            palette.openEfforts()
            pumpMain(until: { palette.effortEditor?.content.rows.first?.note != nil })
          }
        ),
        ("back", { palette.escape() }),
      ])
  }
  func testHarnessConversationEffortFlow() throws {
    let scene = try HarnessEffortScene()
    var palette: HarnessEffortPaletteModel?
    var anchor: HarnessPopoverShotAnchor?
    func open() {
      palette = scene.makeConversationPalette()
      anchor = HarnessPopoverShotAnchor(stream: scene.stream, kind: .effort)
    }
    func close() {
      palette = nil
      anchor = nil
      scene.stream.activePopoverKind = nil
      scene.stream.popoverAnchorHost.stopTracking()
    }
    try flow(
      "harness_conversation_effort_flow", size: NSSize(width: 920, height: 680),
      render: { conversationEffortStage(scene.stream, anchor: anchor, palette: palette) },
      until: { anchor?.isShown ?? true }, appearances: [true, false],
      steps: [
        ("idle", {}),
        ("open", { open() }),
        ("move", { palette?.move(-1) }),
        (
          "next_turn",
          {
            close()
            scene.report(model: "opus", effort: "high", pending: "medium", hasRunningTurn: true)
          }
        ),
        ("applied", { scene.report(model: "opus", effort: "medium", hasRunningTurn: true) }),
        (
          "codex_open",
          {
            scene.report(kind: .codex, model: "gpt-6.3-astra", effort: "max")
            open()
          }
        ),
        (
          "no_effort",
          {
            close()
            scene.report(model: "claude-haiku-4-5-20251001", effort: nil)
          }
        ),
      ])
  }

  @ViewBuilder
  private func conversationEffortStage(
    _ stream: HarnessStreamModel, anchor: HarnessPopoverShotAnchor?,
    palette: HarnessEffortPaletteModel?
  ) -> some View {
    if let anchor, let palette {
      HarnessPopoverShotStage(
        stream: stream, anchor: anchor, preferredWidth: palette.preferredWidth
      ) {
        HarnessEffortPopoverCard(model: palette, maxHeight: $0)
      }
    } else {
      HarnessTabScreenView(model: stream)
        .environment(\.chromeTranslucency, ChromeTranslucency())
        .environment(\.localization, LocalizationStore(language: .ja))
        .environment(\.chromeFontResolver, ChromeFontResolver())
    }
  }
}
