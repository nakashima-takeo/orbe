import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

extension EditorDiffTests {
  func testClosingTheSidebarWidensTheBodyIntoSideBySide() throws {
    try repo.write("a.txt", "one\nTWO\nthree\nfour\n")
    let (tab, _) = tab(width: Theme.Layout.editorDiffSideWidth + 100)
    let pane = tab.group.view.editor
    let diff = try tab.group.editor.openDiff(id("a.txt", .workingTree))
    waitRows(diff, "前提: 左の列を開いた本体ではインライン") { self.removedLines($0) == [1] }
    XCTAssertEqual(diff.presented, .inline)

    pane.sidebar.setOpen(false)
    pumpMain(until: { diff.presented == .side && diff.shownSurfaces.count == 2 }, "並列")
    pane.sidebar.setOpen(true)
    pumpMain(until: { diff.presented == .inline && diff.shownSurfaces.count == 1 }, "インライン")
  }

  func testTheTwoSidesHaveTheSameWidth() throws {
    try repo.write("a.txt", "one\nTWO\nthree\nfour\n")
    let (tab, window) = tab(width: Self.sideWidth)
    let pane = tab.group.view.editor
    let diff = try tab.group.editor.openDiff(id("a.txt", .workingTree))
    for width in [Self.sideWidth, Self.sideWidth + 1] {
      resize(window, width: width)
      pumpMain(until: { diff.presented == .side && diff.shownSurfaces.count == 2 }, "並列")
      let (left, right) = (try engine(diff.oldSurface), try engine(diff.newSurface))
      let widths = (left.size.width, right.size.width)
      XCTAssertEqual(widths.0, widths.1, "窓の幅 \(width)")
      let divider = pane.diffList?.layout.divider.width ?? Theme.Stroke.hairline
      let rest = pane.bodyRect.width - widths.0 - divider - widths.1
      XCTAssertTrue((0...1).contains(rest), "余りは右端の 1pt まで")
      pane.needsLayout = true
      pane.layoutSubtreeIfNeeded()
      XCTAssertEqual(left.size.width, widths.0)
      XCTAssertEqual(right.size.width, widths.1)
    }
  }

  func testADiffShowsTheModeOfTheBodyOnceTheFaceIsVisible() throws {
    try repo.write("a.txt", "one\nTWO\nthree\nfour\n")
    let tab = WorkspaceTab.alone(cwd: repo.root, editorSurfaces: EditorSurfaces(queriesRoot: nil))
    addTeardownBlock { withExtendedLifetime(tab) {} }
    try tab.group.openDiff(id("a.txt", .workingTree))
    let window = hostEditor(tab, width: Self.sideWidth)
    let pane = tab.group.view.editor
    let diff = try XCTUnwrap(pane.diff)
    pumpMain(until: { diff.presented == .side && diff.shownSurfaces.count == 2 }, "窓に載って並列")

    tab.group.view.show(.tab, animated: false)
    resize(window, width: 900)
    tab.group.view.show(.editor, animated: false)
    pumpMain(until: { diff.presented == .inline && diff.shownSurfaces.count == 1 }, "見えてインライン")
  }

  func testAReplyOnAnOldSideLineStaysFocusedAcrossTheModes() throws {
    let remote = Remote()
    remote.threads = [
      GitHubPullRequestReview.Thread(
        id: "T", path: "a.txt", lines: .at(.old, 3), isResolved: false, canReply: true,
        canResolve: true, canUnresolve: false,
        comments: [.init(id: "C", author: "you", body: "本文", createdAt: Date(), isPending: false)])
    ]
    let (diff, right) = try commentedDiff(remote)
    let window = try XCTUnwrap(right.placed.view.window)
    let zone = try XCTUnwrap(diff.comments?.zone(thread: "T"))
    pumpMain(until: { right.rows.block(ofZone: ObjectIdentifier(zone)) != nil }, "前提: 削除行の下に置かれる")
    window.makeFirstResponder(right.placed.view)
    right.focus(zone.composer.field)
    right.replaceText(of: zone.composer.field, with: "返信")

    resize(window, width: Self.sideWidth)
    XCTAssertNotNil(diff.oldSurface, "前提: 並列")
    window.firstResponder?.insertText("続き")
    XCTAssertTrue(zone.composer.text.contains("続き"), "並列でも、窓で打つ字は欄に届く")

    resize(window, width: 900)
    XCTAssertNil(diff.oldSurface, "前提: インライン")
    window.firstResponder?.insertText("!")
    XCTAssertTrue(zone.composer.text.contains("!"), "インラインに戻っても、窓で打つ字は欄に届く")
  }

  func testAnEmptyDraftOnAnOldSideLineSurvivesTheSwitch() throws {
    let (diff, right) = try commentedDiff(Remote())
    let window = try XCTUnwrap(right.placed.view.window)
    let layer = try XCTUnwrap(diff.comments)
    window.makeFirstResponder(right.placed.view)
    layer.surface(right, didMarkFrom: .source(2), to: .source(2))
    let draft = try XCTUnwrap(layer.draft(at: .at(.old, 2)))

    resize(window, width: Self.sideWidth)
    XCTAssertIdentical(layer.draft(at: .at(.old, 2)), draft, "欄は閉じない")
    XCTAssertEqual(try engine(diff.oldSurface).primary, .field(draft.composer.field.id))
    XCTAssertEqual(right.primary, .body)
  }

  func testADraftOnANewSideLineStaysFocusedAcrossTheModes() throws {
    let (diff, right) = try commentedDiff(Remote())
    let window = try XCTUnwrap(right.placed.view.window)
    let layer = try XCTUnwrap(diff.comments)
    window.makeFirstResponder(right.placed.view)
    layer.surface(right, didMarkFrom: .document(1), to: .document(1))
    let draft = try XCTUnwrap(layer.draft(at: .at(.new, 1)))

    resize(window, width: Self.sideWidth)
    XCTAssertNotNil(diff.oldSurface, "前提: 並列")
    window.firstResponder?.insertText("a")
    XCTAssertEqual(draft.composer.text, "a", "並列でも、窓で打つ字は欄に届く")
    resize(window, width: 900)
    XCTAssertIdentical(layer.draft(at: .at(.new, 1)), draft)
    window.firstResponder?.insertText("b")
    XCTAssertEqual(draft.composer.text, "ab", "インラインに戻っても、窓で打つ字は欄に届く")
  }
}
