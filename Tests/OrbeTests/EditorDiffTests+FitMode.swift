import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

/// diff の見せ方は本体の幅で決まる——窓の幅・左の列の開閉のどちらで本体の幅が変わっても見せ方が替わり、面が見えていない間に
/// 幅が変わっても、見えたときの幅で決まる。PR のコメントの欄で打っている最中に替わっても、欄は主のまま残る。
///
/// 並列の左右の面は、既定の等分なら、本体の幅が偶数でも奇数でも互いに同じ幅で、面を本体に載せた確定の後は、配置をやり直しても枠が変わらない。
///
/// 壊れると何が起きるか: 広い窓でもインラインのまま・狭い窓でも並列のまま。並列の左右で、同じ中身の行が違う位置で折れる。
/// diff を開くたびに、面が全幅と半分の幅で 2 回折り返す。制御 API で開いた diff や、⌘E で閉じている間に
/// 窓の幅が変わった diff が、幅に合わない見せ方で出る。⌘⇧B で左の列を閉じただけで、古い側の行にあるスレッドの返信の欄から
/// 焦点が外れて続きの打鍵が捨てられたり、開いただけの新しいコメントの欄が消えたりする。
extension EditorDiffTests {
  /// 左の列を閉じて本体が広がれば並列になり、開いて狭まればインラインに戻る。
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

  /// 既定の等分では、並列の左右の面は同じ幅——本体の幅から境の線を引いた残りが奇数でも、余りは右端に残す。並列に替わって配置した後は、
  /// もう一度配置しても、左右の面の幅は変わらない（並びを載せる所と配置が、同じ式で幅を置く）。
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
      let rest = pane.bodyRect.width - widths.0 - Theme.Stroke.hairline - widths.1
      XCTAssertTrue((0...1).contains(rest), "余りは右端の 1pt まで")
      pane.needsLayout = true
      pane.layoutSubtreeIfNeeded()
      XCTAssertEqual(left.size.width, widths.0)
      XCTAssertEqual(right.size.width, widths.1)
    }
  }

  /// 面が見えていない間に開いた diff と、見えていない間に本体の幅が変わった diff は、面が見えたときの本体の幅で見せ方が
  /// 決まる（制御 API が、窓に載っていない連に diff を開く・⌘E で閉じている間に窓の幅が変わる）。
  func testADiffShowsTheModeOfTheBodyOnceTheFaceIsVisible() throws {
    try repo.write("a.txt", "one\nTWO\nthree\nfour\n")
    let tab = TerminalTab.alone(cwd: repo.root, editorSurfaces: EditorSurfaces(queriesRoot: nil))
    addTeardownBlock { withExtendedLifetime(tab) {} }
    try tab.group.openDiff(id("a.txt", .workingTree))
    let window = hostEditor(tab, width: Self.sideWidth)
    let pane = tab.group.view.editor
    let diff = try XCTUnwrap(pane.diff)
    pumpMain(until: { diff.presented == .side && diff.shownSurfaces.count == 2 }, "窓に載って並列")

    tab.group.view.show(.terminal, animated: false)
    resize(window, width: 900)
    tab.group.view.show(.editor, animated: false)
    pumpMain(until: { diff.presented == .inline && diff.shownSurfaces.count == 1 }, "見えてインライン")
  }

  /// インラインで、古い側の行のスレッドの返信の欄に打っている間に並列へ替わっても、欄は左の面で主のまま残り、窓の焦点も左の面に
  /// 移る。インラインへ戻れば、欄は右の面で主になる。
  func testAReplyOnAnOldSideLineStaysFocusedAcrossTheModes() throws {
    let remote = Remote()
    remote.threads = [
      GitHubPullRequestReview.Thread(
        id: "T", path: "a.txt", lines: .at(.old, 3), isResolved: false, canReply: true,
        canResolve: true, canUnresolve: false,
        comments: [.init(id: "C", author: "you", body: "本文", createdAt: Date(), isPending: false)])
    ]
    let (diff, right) = try commentedDiff(remote)
    let window = try XCTUnwrap(right.place.view.window)
    let zone = try XCTUnwrap(diff.comments?.zone(thread: "T"))
    pumpMain(until: { right.rows.block(ofZone: ObjectIdentifier(zone)) != nil }, "前提: 削除行の下に置かれる")
    window.makeFirstResponder(right.place.view)
    right.focus(zone.composer.field)
    right.replaceText(of: zone.composer.field, with: "返信")

    resize(window, width: Self.sideWidth)
    let left = try engine(diff.oldSurface)
    XCTAssertEqual(left.primary, .field(zone.composer.field.id), "左の面で主のまま")
    XCTAssertTrue(window.firstResponder === left.place.view, "窓の焦点も左の面")
    left.replaceText(of: zone.composer.field, with: "返信の続き")
    XCTAssertEqual(zone.composer.text, "返信の続き")

    resize(window, width: 900)
    XCTAssertNil(diff.oldSurface)
    XCTAssertEqual(right.primary, .field(zone.composer.field.id), "インラインに戻れば右の面で主")
    XCTAssertTrue(window.firstResponder === right.place.view)
  }

  /// インラインで古い側の行に開いただけの新しいコメントの欄（本文が空）は、並列へ替わっても閉じず、左の面で主のまま残る。
  func testAnEmptyDraftOnAnOldSideLineSurvivesTheSwitch() throws {
    let (diff, right) = try commentedDiff(Remote())
    let window = try XCTUnwrap(right.place.view.window)
    let layer = try XCTUnwrap(diff.comments)
    window.makeFirstResponder(right.place.view)
    layer.surface(right, didMarkFrom: .source(2), to: .source(2))
    let draft = try XCTUnwrap(layer.draft(at: .at(.old, 2)))

    resize(window, width: Self.sideWidth)
    XCTAssertIdentical(layer.draft(at: .at(.old, 2)), draft, "欄は閉じない")
    XCTAssertEqual(try engine(diff.oldSurface).primary, .field(draft.composer.field.id))
    XCTAssertEqual(right.primary, .body)
  }

  /// 新しい側の行の欄は、どちらの見せ方でも右の面にあり、替わっても主のまま。
  func testADraftOnANewSideLineStaysFocusedAcrossTheModes() throws {
    let (diff, right) = try commentedDiff(Remote())
    let window = try XCTUnwrap(right.place.view.window)
    let layer = try XCTUnwrap(diff.comments)
    window.makeFirstResponder(right.place.view)
    layer.surface(right, didMarkFrom: .document(1), to: .document(1))
    let draft = try XCTUnwrap(layer.draft(at: .at(.new, 1)))

    resize(window, width: Self.sideWidth)
    XCTAssertNotNil(diff.oldSurface, "前提: 並列")
    XCTAssertEqual(right.primary, .field(draft.composer.field.id))
    XCTAssertTrue(window.firstResponder === right.place.view)
    resize(window, width: 900)
    XCTAssertIdentical(layer.draft(at: .at(.new, 1)), draft)
    XCTAssertEqual(right.primary, .field(draft.composer.field.id))
  }
}
