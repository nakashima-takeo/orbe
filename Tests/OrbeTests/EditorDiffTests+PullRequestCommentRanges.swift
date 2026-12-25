import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

extension EditorDiffTests {
  func testARangeFromARemovedLineToAnAddedLineWritesARangeThread() throws {
    let remote = Remote()
    let (diff, surface) = try commentedDiff(remote)
    let layer = try XCTUnwrap(diff.comments)
    layer.surface(surface, didMarkFrom: .source(2), to: .document(2))
    let range = DiffLineRange(
      start: DiffLine(version: .old, line: 2), end: DiffLine(version: .new, line: 2))
    let draft = try XCTUnwrap(layer.draft(at: range))
    XCTAssertEqual(surface.rows.lineSpan(ofLine: 2)?.override, DiffStyle.draftOverride)
    let removed = surface.rows.contents.compactMap { content -> [InsertedLine]? in
      if case .lines(let lines) = content { return lines }
      return nil
    }.flatMap { $0 }
    XCTAssertEqual(removed.map(\.override), [DiffStyle.draftOverride], "削除行も書いている範囲の地")
    surface.replaceText(of: draft.composer.field, with: "範囲")
    draft.zone(.pressed(PrCommentControl.add))
    pumpMain(until: { layer.draft(at: range) == nil }, "通れば欄が閉じる")
    XCTAssertEqual(
      remote.writes,
      [
        .write(
          .addThread(
            path: "a.txt",
            lines: GitHubLineRange(
              start: GitHubLine(side: .old, line: 3), end: GitHubLine(side: .new, line: 3)),
            commit: remote.head, body: "範囲"))
      ])
  }

  func testCAfterRightClickingARemovedCharacterCommentsOnTheMergedLine() throws {
    try repo.write("a.txt", "one\nlet limit = 4096\nreturn limit\n")
    XCTAssertTrue(repo.git(["commit", "-qam", "limit"]).isSuccess)
    let (diff, tab) = try commentedTab(Remote()) {
      try self.repo.write("a.txt", "zero\none\nlet limit = 256\nreturn limit\n")
    }
    let pane = tab.group.view.editor
    let surface = try engine(diff.newSurface)
    let layer = try XCTUnwrap(diff.comments)
    let stack = try XCTUnwrap(pane.diffList?.stack as? MetalSurfaceStack)
    stack.place.flush()
    XCTAssertEqual(surface.rows.style(ofLine: 2), DiffStyle.modified, "前提: まとまった行")
    let removed = CGPoint(
      x: surface.surfaceLayout.column
        + (CGFloat("let limit = ".count) + 1.3) * surface.config.cell,
      y: surface.topInset + CGFloat(surface.rows.y(ofLine: 2) - surface.scrollPosition.y)
        + surface.config.lineHeight / 2)
    XCTAssertTrue(surface.isOnInsertedCharacter(removed), "前提: 消えた字の上")
    let menu = try XCTUnwrap(
      rightClick(
        stack.place.view,
        at: surface.viewRect(CGRect(origin: removed, size: .zero)).origin))
    XCTAssertEqual(groups(menu).count, 1, "編集の項目だけ")
    XCTAssertTrue(pane.handleCommentKey(.key("c", [])))
    XCTAssertNotNil(layer.draft(at: .at(.new, 2)))
  }

  func testARangeFromAMergedLineToARemovedLineStartsAtTheOldLine() throws {
    try repo.write("a.txt", "one\nlet limit = 128\nlet unused = makeUnusedValue()\nreturn limit\n")
    XCTAssertTrue(repo.git(["commit", "-qam", "limit"]).isSuccess)
    let remote = Remote()
    let (diff, surface) = try commentedDiff(remote) {
      try self.repo.write("a.txt", "one\nlet limit = 256\nreturn limit\n")
    }
    let layer = try XCTUnwrap(diff.comments)
    XCTAssertEqual(surface.rows.style(ofLine: 1), DiffStyle.modified, "前提: まとまった行")
    layer.surface(surface, didMarkFrom: .document(1), to: .source(2))
    let range = DiffLineRange(
      start: DiffLine(version: .old, line: 1), end: DiffLine(version: .old, line: 2))
    let draft = try XCTUnwrap(layer.draft(at: range))
    XCTAssertEqual(
      (0..<3).map { surface.rows.lineSpan(ofLine: $0)?.override },
      [nil, DiffStyle.draftOverride, nil], "まとまった行の地も替わる")
    let removed = surface.rows.contents.flatMap { content -> [InsertedLine] in
      if case .lines(let lines) = content { lines } else { [] }
    }
    XCTAssertEqual(removed.map(\.line), [2], "前提: 削除行は 1 行")
    XCTAssertEqual(removed.map(\.override), [DiffStyle.draftOverride])
    XCTAssertEqual(draft.lines, GitHubLineRange(range), "欄の頭の番号も同じ範囲")
    surface.replaceText(of: draft.composer.field, with: "範囲")
    draft.zone(.pressed(PrCommentControl.add))
    pumpMain(until: { layer.draft(at: range) == nil }, "通れば欄が閉じる")
    XCTAssertEqual(
      remote.writes,
      [
        .write(
          .addThread(
            path: "a.txt",
            lines: GitHubLineRange(
              start: GitHubLine(side: .old, line: 2), end: GitHubLine(side: .old, line: 3)),
            commit: remote.head, body: "範囲"))
      ])
  }

  func testARangeThreadGroundsAllItsRows() throws {
    let remote = Remote()
    remote.threads = [
      GitHubPullRequestReview.Thread(
        id: "T", path: "a.txt",
        lines: GitHubLineRange(
          start: GitHubLine(side: .new, line: 1), end: GitHubLine(side: .new, line: 3)),
        isResolved: false, canReply: true, canResolve: true, canUnresolve: false,
        comments: [
          .init(id: "C", author: "you", body: "本文", createdAt: Date(), isPending: true)
        ])
    ]
    let (diff, surface) = try commentedDiff(remote)
    let zone = try XCTUnwrap(diff.comments?.zone(thread: "T"))
    pumpMain(until: { surface.rows.block(ofZone: ObjectIdentifier(zone)) != nil }, "スレッドが置かれる")
    XCTAssertEqual(
      (0..<4).map { surface.rows.lineSpan(ofLine: $0)?.override },
      [DiffStyle.threadOverride, DiffStyle.threadOverride, DiffStyle.threadOverride, nil])
    XCTAssertEqual(
      surface.rows.boundaries[try XCTUnwrap(surface.rows.block(ofZone: ObjectIdentifier(zone)))], 3,
      "終わりの行の下")
  }

  func testADraftOpensOnlyOnARangeInsideOneHunk() throws {
    let lines = (0..<20).map { "line \($0)" }
    try repo.write("a.txt", lines.joined(separator: "\n") + "\n")
    XCTAssertTrue(repo.git(["commit", "-qam", "twenty lines"]).isSuccess)
    var edited = lines
    edited[1] = "LINE 1"
    edited[18] = "LINE 18"
    let (diff, _) = try commentedDiff(Remote()) {
      try self.repo.write("a.txt", edited.joined(separator: "\n") + "\n")
    }
    let layer = try XCTUnwrap(diff.comments)
    let across = DiffLineRange(
      start: DiffLine(version: .new, line: 2), end: DiffLine(version: .new, line: 16))
    XCTAssertFalse(layer.openDraft(.at(.new, 9)), "コメントできない行")
    XCTAssertFalse(layer.openDraft(across), "まとまりをまたぐ範囲")
    XCTAssertNil(layer.draft(at: .at(.new, 9)))
    XCTAssertNil(layer.draft(at: across))
    XCTAssertTrue(layer.openDraft(.at(.new, 2)), "前提: まとまりの中の行には開く")
  }
}
