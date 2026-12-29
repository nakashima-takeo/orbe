import AppKit
import OrbeEditorCore
import XCTest

@testable import OrbeEditorEngine

extension SurfaceZonesTests {
  func testZoneTextSelectionSpansWrappedLinesAndCopiesTheOriginalText() throws {
    let opened = try hostedRows()
    let surface = opened.surface
    let comment = String(repeating: "折り返して続くコメントの本文。", count: 8)
    let thread = ThreadZone(comment: comment)
    surface.setRows(zone(thread, at: 4))
    let board = privatePasteboard(opened)
    let lines = try XCTUnwrap(surface.zones[ObjectIdentifier(thread)]?.hits.lines)
    XCTAssertGreaterThan(lines.count, 1, "前提: 本文が折り返している")
    let (first, second) = (lines[0], lines[1])
    let from = first.range.location + 3
    let to = second.range.location + 4
    let point = { (line: ZoneHits.Line, offset: Int) in
      self.viewPoint(surface, thread, CGPoint(x: line.x(of: offset) + 0.5, y: line.origin.y - 3))
    }
    try mouse(opened, .leftMouseDown, at: point(first, from))
    try mouse(opened, .leftMouseDragged, at: point(second, to))
    try mouse(opened, .leftMouseUp, at: point(second, to))
    surface.placed.view.copy(nil)
    let expected = (comment as NSString).substring(with: NSRange(location: from, length: to - from))
    XCTAssertEqual(board.string(forType: .string), expected)
  }

  func testCopyingAcrossInlineCodeGivesTheOriginalText() throws {
    let opened = try hostedRows()
    let surface = opened.surface
    let mono = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
    let parts = [
      "前の文 \u{FFFC} と ", "merges(\u{2067}event)", " の後ろ \u{200F}右から ", "שלום\u{2069}",
      " で終わる本文。続く文もある。",
    ]
    let comment = parts.joined()
    let content = ZoneStyledText(
      parts.enumerated().map { index, part in
        (
          part,
          index % 2 == 1
            ? ZoneTextStyle(font: mono, color: ThreadZone.accent, padding: 4)
            : ZoneTextStyle(font: ThreadZone.bodyFont, color: ThreadZone.ink)
        )
      })
    let thread = ThreadZone(comment: comment, content: content)
    surface.setRows(zone(thread, at: 4))
    let board = privatePasteboard(opened)
    let lines = try XCTUnwrap(surface.zones[ObjectIdentifier(thread)]?.hits.lines)
    let codeStart = parts[0].utf16.count
    let first = try XCTUnwrap(lines.first { NSLocationInRange(codeStart, $0.range) })
    let last = try XCTUnwrap(lines.last)
    let at = { (line: ZoneHits.Line, x: CGFloat) in
      self.viewPoint(surface, thread, CGPoint(x: x, y: line.origin.y - 3))
    }
    try mouse(opened, .leftMouseDown, at: at(first, first.x(of: codeStart) + 1))
    try mouse(opened, .leftMouseDragged, at: at(last, last.x(of: NSMaxRange(last.range) - 2)))
    try mouse(opened, .leftMouseUp, at: at(last, last.x(of: NSMaxRange(last.range) - 2)))
    surface.placed.view.copy(nil)
    let to = NSMaxRange(last.range) - 2
    XCTAssertEqual(
      board.string(forType: .string),
      (comment as NSString).substring(with: NSRange(location: codeStart, length: to - codeStart)),
      "余白の上から始めたドラッグ")
    surface.placed.view.selectAll(nil)
    surface.placed.view.copy(nil)
    XCTAssertEqual(board.string(forType: .string), comment, "⌘A")
  }

  func testDoubleClickSelectsAWordAndShiftClickExtendsIt() throws {
    let opened = try hostedRows()
    let surface = opened.surface
    let thread = ThreadZone(comment: "alpha beta gamma delta")
    surface.setRows(zone(thread, at: 4))
    let board = privatePasteboard(opened)
    let line = try XCTUnwrap(surface.zones[ObjectIdentifier(thread)]?.hits.lines.first)
    let at = { (offset: Int) in
      self.viewPoint(surface, thread, CGPoint(x: line.x(of: offset) + 0.5, y: line.origin.y - 3))
    }
    try mouse(opened, .leftMouseDown, at: at(7), clicks: 2)
    try mouse(opened, .leftMouseUp, at: at(7), clicks: 2)
    surface.placed.view.copy(nil)
    XCTAssertEqual(board.string(forType: .string), "beta")
    try mouse(opened, .leftMouseDown, at: at(13), flags: .shift)
    try mouse(opened, .leftMouseUp, at: at(13), flags: .shift)
    surface.placed.view.copy(nil)
    XCTAssertEqual(board.string(forType: .string), "beta gamma")
  }

  func testRedrawingKeepsTheSelectionInTheSameTextById() throws {
    let opened = try hostedRows()
    let surface = opened.surface
    let comments = CommentsZone([("b", "second comment text")])
    surface.setRows(zone(comments, at: 4))
    let board = privatePasteboard(opened)
    let line = try XCTUnwrap(surface.zones[ObjectIdentifier(comments)]?.hits.lines.first)
    let at = { (offset: Int) in
      self.viewPoint(
        surface, comments, CGPoint(x: line.x(of: offset) + 0.5, y: line.origin.y - 3))
    }
    try mouse(opened, .leftMouseDown, at: at(7), clicks: 2)
    try mouse(opened, .leftMouseUp, at: at(7), clicks: 2)
    comments.comments.insert(("a", "a new comment arrives above"), at: 0)
    surface.redrawZone(comments)
    XCTAssertEqual(surface.primary, .zoneText)
    surface.placed.view.copy(nil)
    XCTAssertEqual(board.string(forType: .string), "comment", "同じまとまりの同じ語")
    comments.comments[1].1 = "short"
    surface.redrawZone(comments)
    XCTAssertEqual(surface.primary, .body, "範囲がまとまりの外になれば本文へ")
  }
}

@MainActor
private final class CommentsZone: SurfaceZone {
  var comments: [(AnyHashable, String)]

  init(_ comments: [(AnyHashable, String)]) { self.comments = comments }

  func picture(width: CGFloat) -> ZonePicture {
    ZonePicture.single(
      height: 20 * CGFloat(comments.count) + 8,
      texts: comments.enumerated().map { index, comment in
        ZoneText.laid(
          comment.0, ThreadZone.content(comment.1),
          origin: CGPoint(x: 10, y: 20 * CGFloat(index) + 16))
      })
  }

  func zone(_ event: ZoneEvent) {}
}
