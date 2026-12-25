import Foundation
import OrbeTestSupport
import XCTest

@testable import OrbeEditorCore

@MainActor
final class EditorDocumentOverviewTests: XCTestCase {
  private let registry = LanguageRegistry(queriesRoot: Queries.root)
  private struct Opened {
    let document: EditorDocument
    let surface: FakeTextSurface
    let url: URL
  }

  private func open(_ name: String, _ text: String) throws -> Opened {
    let url = TestScratch.caseDir.appendingPathComponent(name)
    try Data(text.utf8).write(to: url)
    let contents = try EditorDocument.read(url)
    let surface = FakeTextSurface(text: contents.text)
    return Opened(
      document: EditorDocument(url: url, contents: contents, surface: surface, registry: registry),
      surface: surface, url: url)
  }

  func testIndentationAndLineBreakAreDetectedAndPushedToTheSurface() throws {
    let opened = try open("a.swift", "a\r\n  b\r\n    c\r\n  d\r\n")
    let (document, surface, url) = (opened.document, opened.surface, opened.url)
    XCTAssertEqual(document.indentation, Indentation(unit: 2, usesTabs: false))
    XCTAssertEqual(surface.indentation, document.indentation, "開いたとき面へ押す")
    XCTAssertEqual(surface.lineBreak, .crlf, "改行の作法も開いたとき面へ押す")

    try Data("a\n\tb\n\t\tc\n".utf8).write(to: url)
    document.reconcileWithDisk()
    XCTAssertEqual(
      document.indentation, Indentation(unit: 4, usesTabs: true), "丸ごと置き換えで検出し直す")
    XCTAssertEqual(surface.indentation, document.indentation)
    XCTAssertEqual(surface.lineBreak, .lf, "改行の作法も検出し直して押す")
  }

  func testABatchIsAppliedFromTheBackAndReachesReceiversOnce() throws {
    let opened = try open("b.txt", "aa\nbb\ncc\n")
    let (document, surface) = (opened.document, opened.surface)
    document.baseline = "aa\nbb\ncc\n"
    XCTAssertTrue(document.waitUntilCaughtUp())
    let pushed = surface.pulled.count
    var received: [[TextEdit]] = []
    var lengths: [Int] = []
    document.onTextChange = {
      received.append($0.map(\.edit))
      lengths.append(document.text.length)
    }
    surface.apply([
      TextEdit(range: NSRange(location: 0, length: 0), replacement: "  "),
      TextEdit(range: NSRange(location: 6, length: 0), replacement: "  "),
    ])
    XCTAssertEqual(document.text.substring(NSRange(location: 0, length: 13)), "  aa\nbb\n  cc\n")
    XCTAssertEqual(document.text.length, surface.length)
    XCTAssertEqual(document.version, 2)
    XCTAssertEqual(lengths, [13], "束の途中では知らせない")
    XCTAssertEqual(surface.pulled.count, pushed, "行の数を変えない束は、行の印を押し直さない")
    XCTAssertEqual(
      received,
      [
        [
          TextEdit(range: NSRange(location: 6, length: 0), replacement: "  "),
          TextEdit(range: NSRange(location: 0, length: 0), replacement: "  "),
        ]
      ])
    surface.apply([TextEdit(range: NSRange(location: 0, length: 4), replacement: "  ab")])
    XCTAssertEqual(
      received.last, [TextEdit(range: NSRange(location: 3, length: 1), replacement: "b")],
      "変わらない先頭を落とす")
  }

  func testRoleSpansAreFlatNonOverlappingAndInsideTheWindowOnly() throws {
    let text = "// head\nlet a = 1 // tail\n/* block */\n"
    let document = try open("c.swift", text).document
    XCTAssertTrue(document.waitUntilCaughtUp())
    let all = document.roles.roles(in: NSRange(location: 0, length: text.utf16.count))
    for (previous, next) in zip(all, all.dropFirst()) {
      XCTAssertLessThanOrEqual(NSMaxRange(previous.range), next.range.location, "重ならず昇順")
    }
    XCTAssertEqual(
      all.filter { $0.role == .comment }.map(\.range),
      [
        NSRange(location: 0, length: 7), NSRange(location: 18, length: 7),
        NSRange(location: 26, length: 11),
      ])
    XCTAssertEqual(all.first { $0.role == .keyword }?.range, NSRange(location: 8, length: 3))
    let second = document.roles.roles(in: NSRange(location: 8, length: 18))
    XCTAssertTrue(
      second.allSatisfy { NSLocationInRange($0.range.location, NSRange(location: 8, length: 18)) })
    XCTAssertEqual(
      second.filter { $0.role == .comment }.map(\.range), [NSRange(location: 18, length: 7)])
    let cut = document.roles.roles(in: NSRange(location: 30, length: 4))
    XCTAssertEqual(cut.map(\.range), [NSRange(location: 30, length: 4)], "窓が区間を切れば窓の中だけ")
    let plain = try open("p.txt", "// not a comment\n").document
    XCTAssertTrue(plain.waitUntilCaughtUp())
    XCTAssertEqual(plain.roles.roles(in: NSRange(location: 0, length: 5)), [], "文法が無ければ空")
  }

  func testLineMarksArePushedOncePerBatchAndReceiversSeeTheRowsOfEachEdit() throws {
    let opened = try open("h.txt", "aa\nbb\ncc\n")
    let (document, surface) = (opened.document, opened.surface)
    document.baseline = "aa\n"
    XCTAssertTrue(document.waitUntilCaughtUp())
    XCTAssertFalse(document.hunks.isEmpty, "前提: ハンクがある")
    let pushes = surface.lineMarkPushes
    var rows: [[Int]] = []
    document.onTextChange = { rows = $0.map { [$0.start.row, $0.oldEnd.row, $0.newEnd.row] } }
    surface.apply([
      TextEdit(range: NSRange(location: 0, length: 0), replacement: "\n"),
      TextEdit(range: NSRange(location: 5, length: 1), replacement: ""),
    ])
    XCTAssertEqual(surface.lineMarkPushes, pushes + 1)
    XCTAssertEqual(rows, [[1, 2, 1], [0, 0, 1]], "後ろの改行を消す編集、前に改行を足す編集の順")
  }

  func testTextChangeArrivesAfterTheCopyAndRolesFollowFromTheBackground() throws {
    let opened = try open("t.swift", "let a = 1\n")
    let (document, surface) = (opened.document, opened.surface)
    XCTAssertTrue(document.waitUntilCaughtUp())
    let delivered = surface.changedRoles.count
    var edits: [TextEdit] = []
    var seen: [(length: Int, roles: Int)] = []
    document.onTextChange = { batch in
      edits.append(contentsOf: batch.map(\.edit))
      seen.append((document.text.length, document.roles.length))
    }
    surface.replace(NSRange(location: 0, length: 0), with: "// c\n")
    XCTAssertEqual(edits, [TextEdit(range: NSRange(location: 0, length: 0), replacement: "// c\n")])
    XCTAssertEqual(seen.map(\.length), [15])
    XCTAssertEqual(seen.map(\.roles), [15], "役割の並びは本文と同じ長さにずれている")
    XCTAssertEqual(
      document.roles.roles(in: NSRange(location: 5, length: 3)).map(\.role), [.keyword],
      "裏を待たずに、let は前の役割のまま字に付いていく")

    XCTAssertTrue(document.waitUntilCaughtUp())
    XCTAssertEqual(
      document.roles.roles(in: NSRange(location: 0, length: 15)).filter { $0.role == .comment }
        .map(\.range), [NSRange(location: 0, length: 4)])
    let changedRoles = surface.changedRoles.dropFirst(delivered)
    XCTAssertTrue(
      changedRoles.reduce(IndexSet()) { $0.union($1) }.contains(integersIn: 0..<4),
      "挿した comment の区間は役割が変わった")
    XCTAssertEqual(
      surface.pulled.last?.content.roles.roles(in: NSRange(location: 0, length: 15)),
      document.roles.roles(in: NSRange(location: 0, length: 15)), "面は知らせで同じ版の役割を引く")
  }

  func testWordAtTheSelectionReadsTheLineOrItsWindow() throws {
    let long = String(repeating: "a", count: 400) + " " + String(repeating: "b", count: 1500)
    let opened = try open("w.txt", "x yy\r\n" + long + "\n")
    let document = opened.document
    XCTAssertEqual(
      document.word(at: NSRange(location: 3, length: 0)), NSRange(location: 2, length: 2))
    XCTAssertEqual(
      document.word(at: NSRange(location: 4, length: 0)), NSRange(location: 2, length: 2),
      "行末（CRLF の手前）で語の末尾に接する")
    let lineStart = document.text.lineStart(1)
    XCTAssertEqual(
      document.word(at: NSRange(location: lineStart + 1800, length: 0)),
      NSRange(location: lineStart + 1301, length: 600), "窓（前 499）の端で切れる")
  }
}
