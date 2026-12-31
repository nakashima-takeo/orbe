import SwiftUI
import XCTest

@testable import Orbe

@MainActor
final class ClosedAgentMatchVisibilityTests: OrbeTestCase {
  private let match = ClosedAgentMatch("薄紫色")!

  private func item(sent: [String], folder: String? = nil) -> ClosedAgentItem {
    ClosedAgentItem(
      kind: .terminal(sessionId: "a", command: "claude"), cwd: folder ?? "/repo", title: "会話名",
      sentMessages: SentMessages(sent.compactMap { SentMessages.Message($0, sentAt: .now) }),
      titleAtClose: nil, isAtWorkspaceRoot: folder == nil, closedAt: .now)
  }

  func testRowShowsTheWholeMatchBesideAnyFolderName() throws {
    let message = "先に配置を決めてから、余白と字の大きさ、最後に吹き出しの色合いを薄紫色でそろえてください"
    let whole = try highlight(
      ClosedAgentMatchedText(
        text: "薄紫色", match: match, font: Theme.Typography.closedAgentsMessage))
    for (width, folderLength) in [(416, 4), (416, 24), (416, 45), (270, 9)] {
      let folder = "/x/" + String(repeating: "f", count: folderLength)
      let row = try XCTUnwrap(
        ClosedAgentRow.rows(
          [item(sent: ["最初の文", message, "最後の文"], folder: folder)], matching: match
        )
        .first)
      let shown = try highlight(
        ClosedAgentRowView(row: row, match: match).frame(width: CGFloat(width)))
      XCTAssertGreaterThan(Double(shown), Double(whole) * 0.9, "\(width) \(folderLength)")
    }
  }

  func testBubbleShowsTheWholeMatchAtTheEndOfALongMessage() throws {
    let whole = try highlight(
      ClosedAgentMatchedText(text: "薄紫色", match: match, font: Theme.Typography.body))
    let text = String(repeating: "一覧の行と右の詳細の幅を見直して、long な文でも読めるように。", count: 5)
    for length in 98..<106 {
      let detail = ClosedAgentDetailView(
        item: item(sent: [text.prefix(length) + "薄紫色"]), match: match)
      let shown = try highlight(detail.frame(width: 331, height: 364))
      XCTAssertGreaterThan(Double(shown), Double(whole) * 0.9, "\(length)")
    }
  }

  private func highlight(_ view: some View) throws -> Int {
    let renderer = ImageRenderer(
      content: view.background(Color.black).environment(\.colorScheme, .dark))
    renderer.scale = 2
    let image = try XCTUnwrap(renderer.cgImage)
    var pixels = [UInt8](repeating: 0, count: image.width * image.height * 4)
    let context = try XCTUnwrap(
      CGContext(
        data: &pixels, width: image.width, height: image.height, bitsPerComponent: 8,
        bytesPerRow: image.width * 4, space: XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    var accent: NSColor?
    NSAppearance(named: .darkAqua)?.performAsCurrentDrawingAppearance {
      accent = Theme.Color.accentBright.usingColorSpace(.sRGB)
    }
    let color = try XCTUnwrap(accent)
    let target = [color.redComponent, color.greenComponent, color.blueComponent].map {
      Int(($0 * 255).rounded())
    }
    return stride(from: 0, to: pixels.count, by: 4).count { i in
      (0..<3).allSatisfy { abs(Int(pixels[i + $0]) - target[$0]) < 32 }
    }
  }
}
