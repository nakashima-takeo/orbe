import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

extension EditorDiffTests {
  @MainActor
  private struct Commented {
    let remote: Remote
    let pane: EditorPaneView
    let diff: EditorDiff
    let surface: MetalTextSurface
    let zone: PrCommentZone

    func entry() throws -> ZoneEntry {
      try XCTUnwrap(surface.zones[ObjectIdentifier(zone)])
    }

    func lines(_ id: String) -> [ZoneHits.Line] {
      surface.zones[ObjectIdentifier(zone)]?.hits.lines(of: Self.text(id)) ?? []
    }

    static func text(_ id: String) -> AnyHashable { PrCommentTextID(comment: id, block: 0) }
  }

  private func page(_ id: String) -> String { "https://github.com/me/r/pull/7#discussion_\(id)" }

  private func comment(
    _ id: String, _ body: String, isPending: Bool = false, canEdit: Bool = false
  ) -> GitHubPullRequestReview.Comment {
    .init(
      id: id, url: page(id), author: "you", body: body, createdAt: Date(timeIntervalSince1970: 100),
      isPending: isPending, canEdit: canEdit)
  }

  private func thread(_ comments: [GitHubPullRequestReview.Comment])
    -> GitHubPullRequestReview.Thread
  {
    GitHubPullRequestReview.Thread(
      id: "T", path: "a.txt", lines: .at(.new, 3), isResolved: false, canReply: true,
      canResolve: true, canUnresolve: false, comments: comments)
  }

  private func commented(
    _ comments: [GitHubPullRequestReview.Comment], width: CGFloat = 900
  ) throws -> Commented {
    let remote = Remote()
    remote.threads = [thread(comments)]
    let (diff, tab) = try commentedTab(remote, width: width)
    let commented = Commented(
      remote: remote, pane: tab.group.view.editor, diff: diff,
      surface: try engine(diff.newSurface),
      zone: try XCTUnwrap(diff.comments?.zone(thread: "T")))
    pumpMain(
      until: { comments.allSatisfy { !commented.lines($0.id).isEmpty } }, "コメントの本文が組まれる")
    return commented
  }

  private func spot(_ commented: Commented, _ point: CGPoint) throws -> NSPoint {
    let surface = commented.surface
    let block = try XCTUnwrap(surface.rows.block(ofZone: ObjectIdentifier(commented.zone)))
    let top = CGFloat(surface.rows.top(ofBlock: block) - surface.scrollPosition.y)
    return surface.viewRect(
      CGRect(
        x: surface.surfaceLayout.text.minX + point.x, y: surface.topInset + top + point.y,
        width: 0, height: 0)
    ).origin
  }

  private func menu(_ commented: Commented, at point: CGPoint) throws -> NSMenu? {
    rightClick(commented.surface.placed.view, at: try spot(commented, point))
  }

  private func body(_ commented: Commented, _ id: String) throws -> CGPoint {
    let line = try XCTUnwrap(commented.lines(id).first)
    return CGPoint(x: line.origin.x + 4, y: line.origin.y - 3)
  }

  private func gap(_ commented: Commented, after id: String) throws -> CGPoint {
    let line = try XCTUnwrap(commented.lines(id).last)
    return CGPoint(
      x: line.origin.x + 4,
      y: line.band.upperBound + Theme.Layout.editorPrThreadCommentGap / 2)
  }

  private func author(_ commented: Commented, _ id: String) throws -> CGPoint {
    let line = try XCTUnwrap(commented.lines(id).first)
    return CGPoint(x: line.origin.x + 4, y: line.band.lowerBound - 12)
  }

  private func selectAll(_ commented: Commented, _ id: String) throws {
    commented.surface.beginZoneSelection(
      try commented.entry(), text: Commented.text(id), offset: 0, clicks: 1, extending: false)
    commented.surface.selectAllZoneText()
  }

  private var copyOnly: [[String]] { [[title(.menuCopy)]] }
  private var submitted: [[String]] {
    [[.menuCopy, .linkCopy, .editorPrOpenOnGitHub].map(title)]
  }

  private func isCopyEnabled(_ menu: NSMenu) -> Bool? {
    menu.item(withTitle: title(.menuCopy))?.isEnabled
  }

  func testTheCommentMenuActsOnThePressedComment() throws {
    let commented = try commented([
      comment("first", "最初"), comment("reply", "返信"), comment("pending", "未送信", isPending: true),
    ])
    var pages: [String] = []
    commented.pane.onOpenURL = { pages.append($0.absoluteString) }
    for id in ["first", "reply"] {
      for point in [try body(commented, id), try author(commented, id)] {
        let menu = try XCTUnwrap(menu(commented, at: point), id)
        XCTAssertEqual(groups(menu), submitted, id)
        XCTAssertEqual(isCopyEnabled(menu), false, "文を選んでいない")
        try choose(.linkCopy, in: menu)
        XCTAssertEqual(AppPasteboard.current.string(forType: .string), page(id))
        try choose(.editorPrOpenOnGitHub, in: menu)
        XCTAssertEqual(pages.last, page(id))
      }
    }
    XCTAssertEqual(
      groups(try XCTUnwrap(menu(commented, at: try body(commented, "pending")))), copyOnly, "未送信")
  }

  func testACommentGoneFromGitHubOffersNoLink() throws {
    let first = comment("first", "最初")
    let commented = try commented([first, comment("mine", "返信", canEdit: true)])
    let zone = commented.zone
    zone.zone(.pressed(PrCommentControl.edit(comment: "mine")))
    let editor = try XCTUnwrap(zone.editors["mine"]?.composer.field)
    commented.surface.replaceText(of: editor, with: "直しかけ")
    let edited = {
      let frame = try XCTUnwrap(commented.entry().hits.fields.first { $0.field === editor }).frame
      return CGPoint(x: frame.minX, y: frame.minY - 16)
    }
    XCTAssertEqual(
      groups(try XCTUnwrap(menu(commented, at: try edited()))), submitted, "消える前")

    commented.remote.threads = [thread([first])]
    commented.diff.comments?.state.reload()
    pumpMain(until: { zone.subject == .thread(self.thread([first])) }, "コメントが消えたスレッドを読み直す")
    XCTAssertEqual(groups(try XCTUnwrap(menu(commented, at: try edited()))), copyOnly)
    XCTAssertEqual(
      groups(try XCTUnwrap(menu(commented, at: try body(commented, "first")))), submitted,
      "残っているコメント")

    commented.remote.threads = []
    commented.diff.comments?.state.reload()
    pumpMain(until: { zone.notice == .deleted }, "スレッドごと消える")
    XCTAssertEqual(
      groups(try XCTUnwrap(menu(commented, at: try body(commented, "first")))), copyOnly)
  }

  func testNoMenuBetweenAndAroundTheComments() throws {
    let commented = try commented(
      [comment("first", "最初"), comment("reply", "返信")], width: Self.sideWidth - 1)
    let inside = try body(commented, "first")
    let reply = try XCTUnwrap(commented.lines("reply").last).band.upperBound
    let field = try XCTUnwrap(commented.entry().hits.fields.first).frame
    let box = Theme.Layout.editorPrThreadMaxWidth
    let points = [
      "コメントの間": try gap(commented, after: "first"),
      "返信欄の上": CGPoint(x: inside.x, y: (reply + field.minY) / 2),
      "箱の外": CGPoint(
        x: (box + commented.surface.surfaceLayout.text.width) / 2, y: inside.y),
    ]
    for (name, point) in points {
      XCTAssertNil(try menu(commented, at: point), name)
    }
  }

  func testCopyTakesTheTextSelectedInThePressedComment() throws {
    let commented = try commented([comment("first", "一行目\n二行目"), comment("reply", "返信")])
    let lines = commented.lines("first")
    XCTAssertEqual(lines.count, 2, "前提: 2 行の本文")
    try selectAll(commented, "first")
    let text = try body(commented, "first")
    let between = CGPoint(
      x: text.x, y: (lines[0].band.upperBound + lines[1].band.lowerBound) / 2)
    for point in [text, between, try author(commented, "first")] {
      AppPasteboard.current.clearContents()
      try choose(.menuCopy, in: try XCTUnwrap(menu(commented, at: point)))
      XCTAssertEqual(AppPasteboard.current.string(forType: .string), "一行目\n二行目")
    }

    let other = try XCTUnwrap(menu(commented, at: try body(commented, "reply")))
    XCTAssertEqual(isCopyEnabled(other), false)
    XCTAssertEqual(commented.surface.zoneSelectedText, "一行目\n二行目", "選択は残る")
  }

  func testALinkOffersTheMenuOnlyWhileItIsSelected() throws {
    let commented = try commented([comment("first", "See [here](https://example.com/x) first")])
    let link = try XCTUnwrap(
      commented.entry().hits.buttonFrame(of: PrCommentControl.link(comment: "first", index: 0)))
    let points = [link.minY + 0.5, link.midY, link.maxY - 0.5].map {
      CGPoint(x: link.midX, y: $0)
    }
    commented.surface.beginZoneSelection(
      try commented.entry(), text: Commented.text("first"), offset: 0, clicks: 2, extending: false)
    XCTAssertEqual(commented.surface.zoneSelectedText, "See", "前提: リンクの外だけを選んでいる")
    for point in points { XCTAssertNil(try menu(commented, at: point), "\(point.y)") }

    try selectAll(commented, "first")
    for point in points {
      let menu = try XCTUnwrap(menu(commented, at: point), "\(point.y)")
      XCTAssertEqual(isCopyEnabled(menu), true, "\(point.y)")
    }
  }

  func testOnlyAMenuForTheSelectionTakesTheFocus() throws {
    let commented = try commented(
      [comment("first", "選ぶ文"), comment("reply", "返信")], width: Self.sideWidth)
    let layer = try XCTUnwrap(commented.diff.comments)
    let old = try engine(commented.diff.oldSurface)
    let stack = try XCTUnwrap(commented.pane.diffList?.stack)
    try selectAll(commented, "first")
    layer.surface(old, didMarkFrom: .document(0), to: .document(0))
    pumpMain(until: { stack.keySurface === old }, "前提: 左の面の空の欄に焦点")

    let reply = try XCTUnwrap(menu(commented, at: try body(commented, "reply")))
    XCTAssertFalse(reply.allowsContextMenuPlugIns)
    let view = commented.surface.placed.view
    let between = try spot(commented, try gap(commented, after: "first"))
    view.mouseDown(with: view.mouseEvent(.leftMouseDown, at: between, modifierFlags: .control))
    view.mouseUp(with: view.mouseEvent(.leftMouseUp, at: between, modifierFlags: .control))
    XCTAssertTrue(stack.keySurface === old)
    XCTAssertNotNil(layer.draft(at: .at(.old, 0)), "欄は開いたまま")

    let selected = try XCTUnwrap(menu(commented, at: try body(commented, "first")))
    XCTAssertEqual(isCopyEnabled(selected), true)
    XCTAssertTrue(selected.allowsContextMenuPlugIns)
    XCTAssertTrue(stack.keySurface === commented.surface)
  }
}
