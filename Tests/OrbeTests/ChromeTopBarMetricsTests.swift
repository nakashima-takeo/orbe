import AppKit
import SwiftUI
import XCTest

@testable import Orbe

@MainActor
final class ChromeTopBarMetricsTests: OrbeTestCase {
  private let canvasWidth: CGFloat = 600

  private struct Ink {
    let leading: CGFloat
    let trailing: CGFloat
    let centerY: CGFloat
  }

  private func topBarInk(_ configure: (StatusRowModel) -> Void = { _ in }) throws -> Ink {
    let model = StatusRowModel()
    model.update(
      StatusRowModel.Snapshot(
        workspace: "WWWW", home: nil, strip: TabStrip(), selection: .empty,
        location: nil, rollup: []))
    configure(model)

    let appearance = NSAppearance(named: .darkAqua)
    let host = NSHostingView(
      rootView: ZStack {
        Color.black
        StatusRowView(model: model)
      }
      .frame(width: canvasWidth, height: Chrome.barHeight))
    host.frame = NSRect(x: 0, y: 0, width: canvasWidth, height: Chrome.barHeight)
    host.appearance = appearance
    let window = NSWindow(
      contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
    window.appearance = appearance
    window.contentView = host
    holdUntilTestEnds(window)
    host.layoutSubtreeIfNeeded()

    let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
    host.cacheDisplay(in: host.bounds, to: rep)
    return try ink(rep)
  }

  private func ink(_ rep: NSBitmapImageRep) throws -> Ink {
    let scale = CGFloat(rep.pixelsWide) / canvasWidth
    let band = Int(Chrome.headerHeight * scale)
    var leading: Int?
    var last: Int?
    var weighted = 0.0
    var count = 0.0
    for x in 0..<rep.pixelsWide {
      for y in 0..<band {
        guard let color = rep.colorAt(x: x, y: y), color.brightnessComponent > 0.25 else {
          continue
        }
        if leading == nil { leading = x }
        last = x
        weighted += Double(y)
        count += 1
      }
    }
    let first = try XCTUnwrap(leading, "上段に墨が無い（描画が空）")
    let rightmost = try XCTUnwrap(last, "上段に墨が無い（描画が空）")
    return Ink(
      leading: CGFloat(first) / scale,
      trailing: canvasWidth - CGFloat(rightmost + 1) / scale,
      centerY: CGFloat(weighted / count) / scale)
  }

  func testTopBarLeavesTheTrafficLightColumnByDefault() throws {
    let ink = try topBarInk()

    XCTAssertEqual(ink.leading, Chrome.leftColumn, accuracy: 2, "信号機を避ける左の柱")
  }

  func testTopBarCollapsesTheTrafficLightColumnWhenTrafficLightsAreAbsent() throws {
    let absent = try topBarInk { $0.trafficLights = .absent }
    let centered = try topBarInk()
    let lowered = try topBarInk { $0.trafficLights = .over(centerY: Chrome.headerHeight / 2 + 8) }

    XCTAssertEqual(absent.leading, Chrome.edgePad, accuracy: 2, "TopBar の通常の左余白")
    XCTAssertEqual(absent.centerY, centered.centerY, accuracy: 0.5, "信号機へ寄せる縦シフトも消える")
    XCTAssertGreaterThan(
      lowered.centerY, centered.centerY + 2, "信号機が下にあれば寄る＝この計測が寄せ量に反応する")
  }

  func testTopBarTrailingSettingsButtonAlignsToHeaderTrailingPad() throws {
    let normal = try topBarInk()
    let absent = try topBarInk { $0.trafficLights = .absent }
    XCTAssertEqual(
      normal.trailing, Chrome.headerTrailingPad + 5.1, accuracy: 2,
      "TopBar 右端の設定歯車が角寄せ余白に収まる")
    XCTAssertEqual(
      absent.trailing, normal.trailing, accuracy: 0.5,
      "信号機不在で左余白が畳まれても右端位置は変わらない")
  }
}
