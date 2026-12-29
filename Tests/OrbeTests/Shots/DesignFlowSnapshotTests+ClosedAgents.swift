import OrbeSessionLog
import SwiftUI
import XCTest

@testable import Orbe

private let closedAgentsFlowCardSize = NSSize(width: 560, height: 560)
private let closedAgentsRoot = "/Users/me/orbe"

private struct ClosedAgentsFixture {
  let now: Date

  func item(
    _ id: String, _ title: String?, _ cwd: String, ago: TimeInterval,
    origin: SessionEvent.CloseOrigin
  ) -> ClosedAgentItem {
    ClosedAgentItem(
      kind: .terminal(sessionId: id, command: "claude"), cwd: cwd, rootPath: closedAgentsRoot,
      title: title, closedAt: now.addingTimeInterval(-ago), origin: origin)
  }

  var list: [ClosedAgentItem] {
    [
      item("g", "release notes", closedAgentsRoot + "/Sources/Orbe", ago: 45, origin: .gesture),
      item(
        "d", TabTitle.derive(pwd: closedAgentsRoot, root: closedAgentsRoot), closedAgentsRoot,
        ago: 3 * 60 + 20, origin: .process),
      item("a", "PR #142 レビュー対応", closedAgentsRoot, ago: 8 * 60, origin: .agent),
      item(
        "p3", "docs-sync", closedAgentsRoot + "/Tests", ago: 30 * 60 + 20, origin: .process),
      item(
        "p2", "renderer-tests", closedAgentsRoot + "/docs/spec", ago: 30 * 60 + 22,
        origin: .process),
      item(
        "p1", "deploy-api", closedAgentsRoot + "/Sources/orbe-cli", ago: 30 * 60 + 25,
        origin: .process),
      item("c", "swift test", closedAgentsRoot + "/scripts", ago: 2 * 3600, origin: .controlAPI),
      item("u", "emit API 設計", closedAgentsRoot, ago: 3 * 86400, origin: .unresolved),
    ]
  }

  var worst: [ClosedAgentItem] {
    let deep = closedAgentsRoot + "/Sources/Orbe/Features/ClosedAgents/Internal/Rendering/Rows"
    let long = String(repeating: "とても長いタイトル", count: 12)
    return [
      item("w1", long, deep, ago: 12, origin: .unresolved),
      item("w2", nil, deep, ago: 40, origin: .gesture),
    ]
      + (0..<9).map {
        item(
          "m\($0)", "worker-\($0)", "\(deep)/\($0)", ago: TimeInterval(600 + $0), origin: .process)
      }
  }
}

extension DesignFlowSnapshotTests {
  func testClosedAgents() throws {
    let fixture = ClosedAgentsFixture(now: Date())
    let l10n = LocalizationStore(language: .ja)
    let palette = ClosedAgentsPaletteModel(localization: l10n)
    try flow(
      "closed_agents", size: closedAgentsFlowCardSize,
      render: {
        paletteOverlaySnapshot(palette.render, canvas: closedAgentsFlowCardSize)
          .environment(\.localization, l10n)
      },
      steps: [
        ("empty", { palette.setItems([]) }),
        ("list", { palette.setItems(fixture.list) }),
        ("down", { palette.render.onDown() }),
        ("bottom", { palette.render.onJumpBottom() }),
        ("worst", { palette.setItems(fixture.worst) }),
      ])
  }
}
