import SwiftUI
import XCTest

@testable import Orbe

/// 端末リンク ⌘ ホバーの振る舞い flow（通常左下 → ポインタ左下重複で右下退避 →
/// 実 `UpdateToastView` 共存時の左上退避 → トースト共存下の中央省略 → Bidi 混入偽装）。
/// Dark / Light 両外観で撮影する。
extension DesignFlowSnapshotTests {
  private struct LinkHoverFlowStep {
    let label: String
    let displayPrefix: String
    let linkLabel: String
    let url: String
    let pointer: NSPoint
    let bottomLine: Bool
    let toast: Bool
  }

  func testLinkHover() throws {
    let stageSize = NSSize(width: 800, height: 240)
    let translucency = ChromeTranslucency()
    let updateState = UpdateState(currentVersion: "0.27.0")
    let overlay = LinkHoverOverlay(translucency: translucency, updateState: updateState)
    overlay.frame = NSRect(origin: .zero, size: stageSize)
    var current = Self.linkHoverFlowSteps[0]

    try flow(
      "link_hover",
      size: stageSize,
      render: {
        DesignSceneFixtures.LinkHoverStageView(
          model: overlay.model,
          updateState: updateState,
          translucency: translucency,
          displayPrefix: current.displayPrefix,
          linkLabel: current.linkLabel,
          bottomLine: current.bottomLine)
      },
      appearances: [true, false],
      steps: Self.linkHoverFlowSteps.map { step in
        (
          step.label,
          {
            current = step
            if step.toast && !updateState.toastVisible {
              updateState.markReady(
                UpdateState.ReadyInfo(
                  version: "0.28.0", notes: DesignSceneFixtures.updateSampleNotes, date: nil,
                  size: 13_000_000))
            } else if !step.toast && updateState.toastVisible {
              updateState.dismissToast()
            }
            overlay.update(url: step.url, windowPoint: step.pointer)
          }
        )
      })
  }

  private static let linkHoverFlowSteps: [LinkHoverFlowStep] = [
    LinkHoverFlowStep(
      label: "default_bottom_left",
      displayPrefix: "PR #608 merged → ",
      linkLabel: "https://github.com/nakashima-takeo/orbe/pull/608",
      url: "https://github.com/nakashima-takeo/orbe/pull/608",
      pointer: NSPoint(x: 220, y: 140),
      bottomLine: false,
      toast: false),
    LinkHoverFlowStep(
      label: "retreat_bottom_right",
      displayPrefix: "Bottom link: ",
      linkLabel: "https://docs.swift.org/swift-book/documentation/the-swift-programming-language/",
      url: "https://docs.swift.org/swift-book/documentation/the-swift-programming-language/",
      pointer: NSPoint(x: 140, y: 16),
      bottomLine: true,
      toast: false),
    LinkHoverFlowStep(
      label: "retreat_top_left_with_toast",
      displayPrefix: "Bottom link: ",
      linkLabel: "https://docs.swift.org/swift-book/documentation/the-swift-programming-language/",
      url: "https://docs.swift.org/swift-book/documentation/the-swift-programming-language/",
      pointer: NSPoint(x: 140, y: 16),
      bottomLine: true,
      toast: true),
    LinkHoverFlowStep(
      label: "long_url_with_toast_bottom_left",
      displayPrefix: "See reference: ",
      linkLabel: "https://github.com/nakashima-takeo/orbe/blob/main/"
        + "Sources/Orbe/Core/Terminal/UntrustedLink.swift",
      url: "https://github.com/nakashima-takeo/orbe/blob/main/"
        + "Sources/Orbe/Core/Terminal/UntrustedLink.swift?plain=1&tab=readme#L140-L185",
      pointer: NSPoint(x: 220, y: 140),
      bottomLine: false,
      toast: true),
    LinkHoverFlowStep(
      label: "unsafe_spoof",
      displayPrefix: "OSC 8 output: ",
      linkLabel: "https://github.com/nakashima-takeo/orbe",
      url: "https://evil.example/github.com/login\u{202E}lmth.kcom",
      pointer: NSPoint(x: 220, y: 140),
      bottomLine: false,
      toast: false),
  ]
}
