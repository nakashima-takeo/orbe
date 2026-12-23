import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

/// PR のコメントの右クリックのメニュー——対象は押したコメント 1 件で、「コピー」は、そのコメントの中で選んでいる文に効く。
///
/// 壊れると何が起きるか。返信を右クリックしてコピーしたリンクが、スレッドの別のコメントを指す。「コピー」が選んでいない文をコピーする・
/// 選んだ文の上でメニューが出ない。コメントの余白を押したのに、差分の行に効くメニューが出る。右クリックしただけで、開いていた
/// 書きかけの欄が閉じる。サービスに、押したコメントと関係のない文が渡る。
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

    /// コメント `id` の本文の字の行（絵の座標）。
    func lines(_ id: String) -> [ZoneHits.Line] {
      surface.zones[ObjectIdentifier(zone)]?.hits.lines(of: Self.text(id)) ?? []
    }

    /// 1 段だけの本文の、選べる文のまとまり。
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

  /// 新しい側の行 3 の、コメント `comments` のスレッド。
  private func thread(_ comments: [GitHubPullRequestReview.Comment])
    -> GitHubPullRequestReview.Thread
  {
    GitHubPullRequestReview.Thread(
      id: "T", path: "a.txt", lines: .at(.new, 3), isResolved: false, canReply: true,
      canResolve: true, canUnresolve: false, comments: comments)
  }

  /// コメント `comments` のスレッドを置いた PR の diff。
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

  /// 絵の中の点 `point` の、面の並びの view の座標。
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

  /// 絵の中の点 `point` を右クリックして出るメニュー（出なければ nil）。
  private func menu(_ commented: Commented, at point: CGPoint) throws -> NSMenu? {
    rightClick(commented.surface.placed.view, at: try spot(commented, point))
  }

  /// コメント `id` の本文の 1 行目の上の点。
  private func body(_ commented: Commented, _ id: String) throws -> CGPoint {
    let line = try XCTUnwrap(commented.lines(id).first)
    return CGPoint(x: line.origin.x + 4, y: line.origin.y - 3)
  }

  /// コメント `id` と次のコメントの間の点。
  private func gap(_ commented: Commented, after id: String) throws -> CGPoint {
    let line = try XCTUnwrap(commented.lines(id).last)
    return CGPoint(
      x: line.origin.x + 4,
      y: line.band.upperBound + Theme.Layout.editorPrThreadCommentGap / 2)
  }

  /// コメント `id` の、書いた人の行の上の点。
  private func author(_ commented: Commented, _ id: String) throws -> CGPoint {
    let line = try XCTUnwrap(commented.lines(id).first)
    return CGPoint(x: line.origin.x + 4, y: line.band.lowerBound - 12)
  }

  /// コメント `id` の本文を全部選ぶ。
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

  /// リンクと GitHub のページは、返信も含めて押したコメントのもの。未送信のコメントには出ない。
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

  /// 書きかけのために残っているコメントが GitHub から消えていれば、リンクと GitHub のページは出ない——そのコメントだけが
  /// 消えたときも、スレッドごと消えたときも。
  func testACommentGoneFromGitHubOffersNoLink() throws {
    let first = comment("first", "最初")
    let commented = try commented([first, comment("mine", "返信", canEdit: true)])
    let zone = commented.zone
    zone.zone(.pressed(PrCommentControl.edit(comment: "mine")))
    let editor = try XCTUnwrap(zone.editors["mine"]?.composer.field)
    commented.surface.replaceText(of: editor, with: "直しかけ")
    /// 編集の欄の上の、書いた人の行。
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

  /// コメントとコメントの間・返信欄の周り・箱の外では、差分の本文のメニューも出ない。
  func testNoMenuBetweenAndAroundTheComments() throws {
    // 1 列で見せるいちばん広い幅。狭いと、箱の右の余白がスクロールバーのつまみに隠れる。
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

  /// 選んだ文は、行と行の間や書いた人の行を押してもコピーできる。別のコメントを押せばコピーは無効で、選択は残る。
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

  /// 選んだ文の中のリンクは、枠の上下の縁を押してもメニューが出る。選んでいないリンクの上では出ない。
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

  /// 選んでいない文のメニューと、メニューの無い所の ⌃クリックは、焦点を動かさない（動けば、空の書きかけの欄が閉じる）。
  /// 選んだ文のメニューは、焦点をその面へ移す。サービスは、焦点のある面の選んだ文に効くので、このときだけ足す。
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
