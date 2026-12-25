import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

extension EditorDiffTests {
  func testPressingAPendingCommentRevealsItsLineAndOpensItsThread() throws {
    let remote = Remote()
    remote.threads = [
      pendingThread("T_far", line: 150, resolved: true),
      pendingThread("T_mid", line: 80, resolved: true),
    ]
    let opened = try longCommentedTab(remote, withSecondFile: true)
    let pane = opened.tab.group.view.editor
    let state = try XCTUnwrap(pane.pullRequest.state)
    _ = try open(state, path: "b.txt", into: opened.tab)
    XCTAssertEqual(pane.diff?.id.path, "b.txt", "前提: ほかのファイルの diff を見ている")
    let review = pane.reviewPopup
    review.onOpenURL = { XCTFail("置ける行ではブラウザを開かない: \($0)") }
    pumpMain(until: { review.canOpen }, "前提: レビューを開ける")
    let list = pane.pullRequestList.list
    pumpMain(until: { list.window != nil }, "前提: PR の一覧が窓に載る")
    pane.window?.makeFirstResponder(list)
    review.toggle()
    XCTAssertTrue(review.isOpen, "前提: ポップアップが開く")

    review.press(try XCTUnwrap(state.pendingComments.first { $0.thread == "T_far" }))
    XCTAssertFalse(review.isOpen, "ポップアップが閉じる")
    XCTAssertEqual(pane.pullRequest.selection, .overview, "PR の一覧で「概要」の行を選ぶ")
    XCTAssertEqual(pane.shownDiffList, .pullRequestOverview(state), "概要の一覧が出る")
    let overviewList = try XCTUnwrap(pane.diffList)
    let diff = try overviewDiff("a.txt", in: pane)
    pumpMain(until: { pane.window?.firstResponder === pane.focusTarget }, "焦点は本文へ移る")
    pumpMain(until: { diff.placement == .placed && diff.newSurface != nil }, "位置を決める")
    let surface = try engine(diff.newSurface)
    pumpMain(until: { self.shows(surface, line: 149) }, "行 150 が見える")
    XCTAssertEqual(diff.comments?.zone(thread: "T_far")?.isCollapsed, false, "畳んだスレッドが開く")
    XCTAssertEqual(diff.comments?.zone(thread: "T_far")?.isHighlighted, true, "スレッドが強調される")

    pumpMain(
      until: { diff.comments?.zone(thread: "T_mid")?.isCollapsed == true },
      "前提: 行 80 の畳んだスレッドを置いてある")
    review.press(try XCTUnwrap(state.pendingComments.first { $0.thread == "T_mid" }))
    XCTAssertTrue(pane.diffList === overviewList, "前提: 同じ概要の一覧のまま")
    pumpMain(until: { self.shows(surface, line: 79) }, "置いてあるスレッドなら、行 80 へ動く")
    XCTAssertEqual(diff.comments?.zone(thread: "T_mid")?.isCollapsed, false, "置いてある畳んだスレッドが開く")
  }

  func testPressingAnOldSidePendingCommentRevealsItsOldLine() throws {
    let lines = (1...300).map { "line \($0)" }
    try repo.write("a.txt", lines.joined(separator: "\n") + "\n")
    XCTAssertTrue(repo.git(["commit", "-qam", "long"]).isSuccess)
    let remote = Remote()
    remote.threads = [
      pendingThread("T_context", line: 150, side: .old),
      pendingThread("T_replaced", line: 60, side: .old),
    ]
    let opened = try commentedTab(remote) {
      let replaced = lines[..<10] + (1...50).map { "new \($0)" } + lines[110...]
      try self.repo.write("a.txt", replaced.joined(separator: "\n") + "\n")
    }
    let pane = opened.tab.group.view.editor
    let state = try XCTUnwrap(pane.pullRequest.state)
    pane.reviewPopup.onOpenURL = { XCTFail("置ける行ではブラウザを開かない: \($0)") }
    let press = { (thread: String) in
      pane.reviewPopup.press(try XCTUnwrap(state.pendingComments.first { $0.thread == thread }))
    }

    try press("T_context")
    let overviewList = try XCTUnwrap(pane.diffList)
    let diff = try overviewDiff("a.txt", in: pane)
    pumpMain(until: { diff.placement == .placed && diff.newSurface != nil }, "前提: 位置を決める")
    let inline = try engine(diff.newSurface)
    pumpMain(until: { self.shows(inline, line: 99) }, "インラインで新しい版の行 100 が見える")
    pumpMain(until: { diff.comments?.zone(thread: "T_replaced") != nil }, "前提: スレッドが置かれる")
    try press("T_replaced")
    XCTAssertTrue(pane.diffList === overviewList, "前提: 同じ概要の一覧のまま")
    let zone = try XCTUnwrap(diff.comments?.zone(thread: "T_replaced"))
    pumpMain(
      until: { self.shows(inline, zone: zone) },
      "置いてあるスレッドなら、差し込んだ削除行（古い版の行 60）の下のスレッドが見える")

    resize(try XCTUnwrap(pane.window), width: Self.sideWidth)
    pumpMain(until: { diff.oldSurface != nil }, "前提: 並列")
    let left = try engine(diff.oldSurface)
    for (thread, line) in [("T_replaced", 59), ("T_context", 149)] {
      try engine(diff.newSurface).scroll(toFirstLine: 0)
      XCTAssertFalse(shows(left, line: line), "前提: 左の面の行 \(line + 1) は見えていない")
      try press(thread)
      pumpMain(until: { self.shows(left, line: line) }, "並列で左の面の行 \(line + 1) が見える")
    }
  }

  func testPressingTheLastCommentOfALongThreadRevealsThatComment() throws {
    let remote = Remote()
    let body = (1...4).map { "段落 \($0)" }.joined(separator: "\n\n")
    remote.threads = [
      GitHubPullRequestReview.Thread(
        id: "T_long", path: "a.txt", lines: .at(.new, 100), isResolved: false, canReply: true,
        canResolve: true, canUnresolve: false,
        comments: (1...30).map {
          .init(
            id: "C\($0)", author: "you", body: body,
            createdAt: Date(timeIntervalSince1970: Double($0)),
            isPending: $0 == 30)
        })
    ]
    let opened = try longCommentedTab(remote, withSecondFile: true)
    let pane = opened.tab.group.view.editor
    let state = try XCTUnwrap(pane.pullRequest.state)
    pane.reviewPopup.onOpenURL = { XCTFail("置ける行ではブラウザを開かない: \($0)") }
    _ = try open(state, path: "b.txt", into: opened.tab)
    let pending = try XCTUnwrap(state.pendingComments.first)
    XCTAssertEqual(pending.id, "C30", "前提: 押すのは最後のコメント")

    pane.reviewPopup.press(pending)
    let overviewList = try XCTUnwrap(pane.diffList)
    let diff = try overviewDiff("a.txt", in: pane)
    pumpMain(until: { diff.placement == .placed && diff.newSurface != nil }, "前提: 位置を決める")
    let surface = try engine(diff.newSurface)
    pumpMain(until: { self.showsComment(surface, diff, "C30") }, "概要の一覧で、押したコメントが見える")

    surface.scroll(toFirstLine: 0)
    XCTAssertFalse(showsComment(surface, diff, "C30"), "前提: 押したコメントは見えていない")
    pane.reviewPopup.press(pending)
    XCTAssertTrue(pane.diffList === overviewList, "前提: 同じ概要の一覧のまま")
    pumpMain(
      until: { self.showsComment(surface, diff, "C30") }, "同じ一覧でも、押したコメントが見える")
  }

  func testAUserOperationBeforeTheThreadIsPlacedCancelsTheReveal() throws {
    let remote = Remote()
    let opened = try longCommentedTab(remote)
    let pane = opened.tab.group.view.editor
    pane.reviewPopup.onOpenURL = { XCTFail("ブラウザを開かない: \($0)") }
    let state = try XCTUnwrap(pane.pullRequest.state)
    pane.showOverview()
    let diff = try overviewDiff("a.txt", in: pane)
    pumpMain(until: { diff.placement == .placed && diff.newSurface != nil }, "前提: 位置を決める")
    openAllFolds(diff)
    let surface = try engine(diff.newSurface)
    let head = remote.head
    let stale = String(repeating: "0", count: 40)
    let release = {
      let answers = remote.heldReviews
      remote.heldReviews = []
      for answer in answers { answer() }
    }
    for (index, (name, operate)) in try userOperations(on: surface).enumerated() {
      let id = "T\(index)"
      let line = 100 + index * 20
      remote.head = stale
      remote.threads.append(pendingThread(id, line: line))
      remote.holdsReviews = true
      state.reload()
      pumpMain(until: { !remote.heldReviews.isEmpty }, "\(name): 前提: 読みの答えを留める")
      release()
      pumpMain(
        until: { state.review?.headCommit == stale && !remote.heldReviews.isEmpty },
        "\(name): 前提: ずれた版を読み、揃える読み直しの答えを留める")
      XCTAssertNil(diff.comments?.zone(thread: id), "\(name): 前提: まだ置かれていない")
      surface.scroll(toFirstLine: 0)
      pane.reviewPopup.press(try XCTUnwrap(state.pendingComments.first { $0.thread == id }))
      try operate()

      remote.head = head
      remote.holdsReviews = false
      release()
      pumpMain(
        until: { diff.comments?.zone(thread: id).map { !$0.isTypesetting } ?? false },
        "\(name): 前提: 版が揃ってスレッドが置かれ、本文を組み終える")
      if index == 0 {
        pumpMain(until: { self.shows(surface, line: line - 1) }, "\(name): 置かれたスレッドの行が見える")
      } else {
        XCTAssertTrue(
          holds(for: Theme.Motion.slow + 0.1) { !self.shows(surface, line: line - 1) },
          "\(name): 置かれたスレッドへ画面を動かさない")
      }
    }
  }

  func testAWriteFinishingBeforeTheHeadsAreComparedKeepsTheReveal() throws {
    var lines = (1...200).map { "line \($0)" }
    try repo.write("a.txt", lines.joined(separator: "\n") + "\n")
    XCTAssertTrue(repo.git(["commit", "-qam", "long"]).isSuccess)
    let remote = Remote()
    remote.threads = [pendingThread("T", line: 150)]
    lines[2] = "THREE"
    let opened = try commentedTab(remote) {
      try self.repo.write("a.txt", lines.joined(separator: "\n") + "\n")
    }
    let pane = opened.tab.group.view.editor
    pane.reviewPopup.onOpenURL = { XCTFail("ブラウザを開かない: \($0)") }
    let state = try XCTUnwrap(pane.pullRequest.state)
    pane.showOverview()
    let diff = try overviewDiff("a.txt", in: pane)
    pumpMain(until: { diff.comments?.shownThreads["T"] != nil }, "前提: スレッドが置かれる")
    let release = {
      let answers = remote.heldReviews
      remote.heldReviews = []
      for answer in answers { answer() }
    }

    lines[3] = "FOUR"
    try repo.write("a.txt", lines.joined(separator: "\n") + "\n")
    XCTAssertTrue(repo.git(["commit", "-qam", "push"]).isSuccess)
    let pushed = repo.head()
    remote.content = try XCTUnwrap(remote.content).withHead(pushed)
    remote.holdsReviews = true
    state.reload()
    pumpMain(
      until: {
        diff.comments?.placed?.ends.head == pushed && !remote.heldReviews.isEmpty
          && diff.comments?.isSettled == true
      }, "前提: push の後の両端を見せ、レビューのやりとりの答えを留める")
    XCTAssertNil(diff.comments?.shownThreads["T"], "前提: スレッドはまだ置かれていない")
    let surface = try engine(diff.newSurface)
    surface.scroll(toFirstLine: 0)
    pane.reviewPopup.press(try XCTUnwrap(state.pendingComments.first { $0.thread == "T" }))

    var written = false
    XCTAssertTrue(
      state.writeReview(.setResolved(thread: "T", true)) { _ in written = true }, "前提: 書き込みを受け付ける")
    release()
    pumpMain(until: { remote.heldReviews.count == 1 }, "前提: 書き込みの後の読み直しの答えを留める")
    release()
    pumpMain(
      until: { written && !remote.heldReviews.isEmpty && diff.comments?.isSettled == true },
      "前提: 書き込みが終わり、揃える読み直しの答えを留める")
    XCTAssertNotNil(diff.comments?.revealRequest, "書き込みが終わっても、頼みは残る")

    remote.head = pushed
    remote.holdsReviews = false
    release()
    pumpMain(
      until: { diff.comments?.zone(thread: "T").map { !$0.isTypesetting } ?? false },
      "前提: 版が揃ってスレッドが置かれ、本文を組み終える")
    let shown = try engine(diff.newSurface)
    pumpMain(until: { self.shows(shown, line: 149) }, "置かれたスレッドの行が見える")
  }

  private func longCommentedTab(_ remote: Remote, withSecondFile: Bool = false) throws -> (
    diff: EditorDiff, tab: WorkspaceTab
  ) {
    var lines = (1...200).map { "line \($0)" }
    try repo.write("a.txt", lines.joined(separator: "\n") + "\n")
    XCTAssertTrue(repo.git(["commit", "-qam", "long"]).isSuccess)
    return try commentedTab(remote) {
      lines[2] = "THREE"
      try self.repo.write("a.txt", lines.joined(separator: "\n") + "\n")
      if withSecondFile {
        try self.repo.write("b.txt", "b\n")
        XCTAssertTrue(self.repo.git(["add", "b.txt"]).isSuccess)
      }
    }
  }

  private func overviewDiff(_ path: String, in pane: EditorPaneView) throws -> EditorDiff {
    let list = try XCTUnwrap(pane.diffList)
    let key = try XCTUnwrap(list.files.first { $0.path == path })
    pumpMain(until: { list.diff(of: key) != nil }, "前提: \(path) の区画を用意する")
    return try XCTUnwrap(list.diff(of: key))
  }

  private func userOperations(on surface: MetalTextSurface) throws -> [(String, () throws -> Void)]
  {
    let view = surface.placed.view
    let window = try XCTUnwrap(view.window)
    surface.placed.stack.keySurface = surface
    let down = String(UnicodeScalar(NSEvent.SpecialKey.downArrow.rawValue)!)
    return [
      ("操作なし", {}),
      (
        "スクロール",
        {
          let event = try XCTUnwrap(
            CGEvent(
              scrollWheelEvent2Source: SyntheticInput.source, units: .line, wheelCount: 1,
              wheel1: -1, wheel2: 0, wheel3: 0))
          view.scrollWheel(with: try XCTUnwrap(NSEvent(cgEvent: event)))
        }
      ),
      (
        "押下",
        {
          let point = view.convert(
            NSPoint(x: view.bounds.midX, y: view.bounds.minY + Theme.Layout.editorDiffHeader + 20),
            to: nil)
          view.mouseDown(with: .mouse(.leftMouseDown, at: point, in: window))
          view.mouseUp(with: .mouse(.leftMouseUp, at: point, in: window))
        }
      ),
      (
        "打鍵",
        {
          window.makeFirstResponder(view)
          self.deliverKeyDown(.key(down, []), to: window)
        }
      ),
      (
        "⌘ 付きのキー",
        {
          window.makeFirstResponder(view)
          XCTAssertTrue(
            view.performKeyEquivalent(with: .key(down, [.command, .option])), "前提: 面が処理する")
        }
      ),
    ]
  }

  private func showsComment(_ surface: MetalTextSurface, _ diff: EditorDiff, _ comment: String)
    -> Bool
  {
    guard let zone = diff.comments?.zone(thread: "T_long"), !zone.isTypesetting,
      let span = zone.commentSpans[comment]
    else { return false }
    surface.flush()
    guard let block = surface.rows.block(ofZone: ObjectIdentifier(zone)) else { return false }
    let lineHeight = surface.rows.lineHeight
    let (first, visible) = surface.viewportLines
    let top = surface.rows.top(ofBlock: block) + span.lowerBound
    let bottom = surface.rows.top(ofBlock: block) + span.upperBound
    return top >= Double(first) * lineHeight - 0.5
      && bottom <= Double(first + visible) * lineHeight + 0.5
  }

  private func shows(_ surface: MetalTextSurface, zone: PrCommentZone) -> Bool {
    surface.flush()
    guard let block = surface.rows.block(ofZone: ObjectIdentifier(zone)) else { return false }
    let (first, visible) = surface.viewportLines
    let unit = surface.rows.unit(ofBlock: block)
    return unit >= Double(first) && unit < Double(first + visible)
  }

  private func pendingThread(
    _ id: String, line: Int, side: GitHubDiffSide = .new, resolved: Bool = false
  ) -> GitHubPullRequestReview.Thread {
    GitHubPullRequestReview.Thread(
      id: id, path: "a.txt", lines: .at(side, line), isResolved: resolved, canReply: true,
      canResolve: true, canUnresolve: false,
      comments: [.init(id: "\(id)-C", author: "me", body: "本文", createdAt: Date(), isPending: true)]
    )
  }
}
