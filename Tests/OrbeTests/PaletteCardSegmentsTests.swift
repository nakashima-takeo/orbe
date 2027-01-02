import AppKit
import OrbeSound
import SwiftUI
import XCTest

@testable import Orbe

@MainActor
final class PaletteCardSegmentsTests: PaletteCardWindowTestCase {
  private func model() -> SettingsPaletteModel {
    SettingsPaletteModel(
      values: ScopedSettingsValues(global: SettingsLayer()), fontNames: [], agents: ["claude"],
      localization: LocalizationStore(language: .ja))
  }

  private func drillIntoSound(_ p: SettingsPaletteModel) throws -> NSWindow {
    let window = mount(p.render)
    p.render.selected = try XCTUnwrap(p.rootRowIndex(for: .notificationSound))
    p.render.onActivate()
    flush(window)
    XCTAssertEqual(
      p.render.segments.map(\.label), ["完了", "入力待ち"], "前提: この面がリスト直上のセグメントを立てている")
    return window
  }

  func testLeadingSegmentsTellSameLabelsApartAndKeepTheTrailingViewAtTheRightEnd() {
    var tapped: [String] = []
    let bar = PaletteSegmentBar(
      items: (0..<2).map { PaletteModel.Segment(id: $0, label: "Mac mini", active: $0 == 1) },
      layout: .leading(
        trailing: AnyView(
          Color.clear.frame(width: 40, height: 24).contentShape(Rectangle())
            .onTapGesture { tapped.append("trailing") })),
      isActive: \.active,
      onSelect: { index, _ in tapped.append("\(index)") },
      label: { segment, _ in Text(segment.label) })
    let size = NSSize(width: 560, height: 24)
    let window = host(NSHostingView(rootView: bar.frame(width: size.width)), size: size)
    placeOffscreen(window)

    var lastSegmentX: CGFloat = 0
    for x in stride(from: CGFloat(10), to: size.width, by: 20) {
      let before = tapped.count
      click(NSPoint(x: x, y: size.height / 2), in: window)
      if tapped.count > before, tapped.last != "trailing" { lastSegmentX = x }
    }

    XCTAssertEqual(
      tapped.reduce(into: [String]()) { if $0.last != $1 { $0.append($1) } },
      ["0", "1", "trailing"])
    XCTAssertLessThan(lastSegmentX, size.width / 2, "左に詰めて並ぶ")
  }

  func testActivateAfterPreviewingDoesNotCrash() throws {
    let p = model()
    let window = try drillIntoSound(p)

    let startRow = p.render.selected
    send(125, "\u{F701}", to: window)
    send(125, "\u{F701}", to: window)
    flush(window)
    XCTAssertEqual(
      p.render.selected, (startRow + 2) % p.render.rows.count, "↓↓ が届いて試聴行が 2 行進んだ")

    send(36, "\r", to: window)
    flush(window)

    XCTAssertTrue(p.render.segments.isEmpty, "root ではセグメントが消える")
    XCTAssertNil(p.render.breadcrumb, "root へ戻っている")
  }
}
