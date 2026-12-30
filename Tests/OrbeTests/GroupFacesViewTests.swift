import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

final class GroupFacesViewTests: OrbeTestCase {
  private let size = NSSize(width: 1000, height: 400)

  private func laidOut(open: Bool = false) -> LoneTab {
    let tab = LoneTab(cwd: "/tmp")
    tab.faces.view.show(open ? .editor : .tab, animated: false)
    tab.faces.view.frame = NSRect(origin: .zero, size: size)
    tab.faces.view.layoutSubtreeIfNeeded()
    return tab
  }

  private func hosted(_ tab: LoneTab) -> NSWindow {
    let window = OrbeWindowFake(
      contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless],
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = tab.faces.view
    tab.faces.view.reduceMotion = false
    tab.faces.view.layoutSubtreeIfNeeded()
    return holdUntilTestEnds(window)
  }

  private func rect(of view: NSView, in container: NSView) -> NSRect {
    view.convert(view.bounds, to: container)
  }

  func testClosedShowsTheTerminalAcrossTheWholeContainer() {
    let tab = laidOut()
    let view = tab.faces.view

    XCTAssertTrue(view.editor.isHiddenOrHasHiddenAncestor, "閉じたエディター面は隠れる（根のサービスを離す）")
    XCTAssertFalse(tab.tab.terminal!.isHiddenOrHasHiddenAncestor)
    XCTAssertEqual(rect(of: tab.tab.terminal!, in: view), NSRect(origin: .zero, size: size))
    XCTAssertEqual(tab.tab.surface!.bounds.size, size)
  }

  func testOpenCoversTheContainerAndHidesTheTerminalWithoutResizingIt() {
    let tab = laidOut(open: true)
    let view = tab.faces.view

    XCTAssertFalse(view.editor.isHiddenOrHasHiddenAncestor)
    XCTAssertEqual(try XCTUnwrap(view.editor.superview).alphaValue, 1)
    XCTAssertEqual(rect(of: view.editor, in: view), NSRect(origin: .zero, size: size))
    XCTAssertTrue(tab.tab.terminal!.isHiddenOrHasHiddenAncestor, "開いている間は下の端末を見せない")
    XCTAssertTrue(tab.tab.surface!.wantsRendering, "覆われても描き続ける")
    XCTAssertEqual(tab.tab.surface!.bounds.size, size, "覆われても寸法は器のまま")
  }

  func testPeekMakesTheEditorInvisibleWithoutHidingIt() throws {
    let tab = laidOut(open: true)
    let window = hosted(tab)
    defer { window.contentView = nil }
    let view = tab.faces.view
    window.makeFirstResponder(view.editor)

    view.show(.peek, animated: false)
    XCTAssertTrue(view.isEditorOpen, "透かしてもエディターは開いたまま")
    XCTAssertFalse(view.editor.isHiddenOrHasHiddenAncestor, "エディター面は隠さない")
    XCTAssertEqual(try XCTUnwrap(view.editor.superview).alphaValue, 1, "上のバーは残る")
    XCTAssertEqual(view.editor.belowBar.alphaValue, 0, "バーより下は見えない")
    XCTAssertTrue(view.editor.isPeeking, "バーの案内は押している間の姿")
    XCTAssertFalse(tab.tab.terminal!.isHiddenOrHasHiddenAncestor, "端末が見える")
    let face = try XCTUnwrap(tab.tab.terminal!.superview)
    XCTAssertEqual(
      rect(of: face, in: view),
      NSRect(
        x: 0, y: Theme.Layout.editorBar, width: size.width,
        height: size.height - Theme.Layout.editorBar),
      "端末面はバーの下端から下だけ見せる")
    XCTAssertEqual(
      rect(of: tab.tab.terminal!, in: view), NSRect(origin: .zero, size: size), "端末の枠は器いっぱいのまま")
    XCTAssertEqual(tab.tab.surface!.bounds.size, size, "端末の大きさは変えない")
    XCTAssertTrue(window.firstResponder === view.editor, "フォーカスは動かない")

    view.show(.editor, animated: false)
    XCTAssertTrue(tab.tab.terminal!.isHiddenOrHasHiddenAncestor)
    XCTAssertEqual(view.editor.belowBar.alphaValue, 1)
    XCTAssertFalse(view.editor.isPeeking)
    XCTAssertEqual(
      rect(of: try XCTUnwrap(tab.tab.terminal!.superview), in: view),
      NSRect(origin: .zero, size: size))
    XCTAssertTrue(window.firstResponder === view.editor)
  }

  func testOnlyTheShownTerminalRendersEvenWhileCovered() {
    let tab = laidOut(open: true)
    let sibling = WorkspaceTab(
      id: TestTabIds.next(), cwd: "/tmp", group: tab.tab.group, terminal: TabTerminalFake())
    sibling.terminalBody!.makeFace()
    let view = tab.faces.view

    view.add(face: sibling.tabFace!)
    XCTAssertTrue(tab.tab.surface!.wantsRendering)
    XCTAssertFalse(sibling.surface!.wantsRendering, "差しただけの兄弟は描かない")

    view.show(face: sibling.tabFace!)
    XCTAssertTrue(sibling.surface!.wantsRendering, "覆われたまま見せ始めた端末が描く")
    XCTAssertFalse(tab.tab.surface!.wantsRendering, "見せなくなった端末は止まる")
  }

  func testHidingTheContainerOrAnAncestorStopsRendering() {
    let tab = laidOut(open: true)
    let view = tab.faces.view
    let parent = NSView()
    parent.addSubview(view)

    view.isHidden = true
    XCTAssertFalse(tab.tab.surface!.wantsRendering, "器が隠れると止まる")
    view.isHidden = false
    XCTAssertTrue(tab.tab.surface!.wantsRendering)

    parent.isHidden = true
    XCTAssertFalse(tab.tab.surface!.wantsRendering, "祖先が隠れても止まる")
    parent.isHidden = false
    XCTAssertTrue(tab.tab.surface!.wantsRendering)
  }

  func testRemovingStopsRenderingUnlessTheTerminalMovedAway() {
    let tab = laidOut()
    let view = tab.faces.view

    view.remove(face: tab.tab.tabFace!)
    XCTAssertFalse(tab.tab.surface!.wantsRendering, "外した端末は描かない")

    let moving = WorkspaceTab(
      id: TestTabIds.next(), cwd: "/tmp", group: tab.tab.group, terminal: TabTerminalFake())
    moving.terminalBody!.makeFace()
    let destination = LoneTab(cwd: "/tmp").faces.view
    view.add(face: moving.tabFace!)
    view.show(face: moving.tabFace!)
    destination.add(face: moving.tabFace!)
    destination.show(face: moving.tabFace!)
    view.remove(face: moving.tabFace!)
    XCTAssertTrue(moving.surface!.wantsRendering, "移り先で見せている端末には触れない")
  }

  func testSiblingTerminalsShareTheContainerSizeAndShowingDoesNotResize() {
    let tab = laidOut()
    let sibling = WorkspaceTab(
      id: TestTabIds.next(), cwd: "/tmp", group: tab.tab.group, terminal: TabTerminalFake())
    sibling.terminalBody!.makeFace()
    let view = tab.faces.view

    view.add(face: sibling.tabFace!)
    XCTAssertTrue(sibling.terminal!.isHidden, "差した端末は隠れている")
    XCTAssertTrue(view.shownFace?.view === tab.tab.terminal)
    XCTAssertEqual(sibling.surface!.bounds.size, size, "差した瞬間から器の寸法")

    view.frame = NSRect(x: 0, y: 0, width: 1200, height: 600)
    view.layoutSubtreeIfNeeded()
    XCTAssertEqual(sibling.surface!.bounds.size, NSSize(width: 1200, height: 600), "隠れた兄弟も器に従う")

    view.show(face: sibling.tabFace!)
    view.layoutSubtreeIfNeeded()
    XCTAssertTrue(tab.tab.terminal!.isHidden)
    XCTAssertFalse(sibling.terminal!.isHidden)
    XCTAssertEqual(sibling.surface!.bounds.size, NSSize(width: 1200, height: 600))
    XCTAssertEqual(tab.tab.surface!.bounds.size, NSSize(width: 1200, height: 600))
  }

  func testReduceMotionMakesTheChangeImmediate() {
    let tab = laidOut()
    let window = hosted(tab)
    defer { window.contentView = nil }
    tab.faces.view.reduceMotion = true

    tab.faces.view.show(.editor, animated: true)
    XCTAssertTrue(tab.tab.terminal!.isHiddenOrHasHiddenAncestor, "開き終わりの見え方")
  }

  func testFadeKeepsBothFacesUntilTheLastStartedFadeEnds() {
    let tab = laidOut()
    let window = hosted(tab)
    defer { window.contentView = nil }
    let view = tab.faces.view

    view.show(.editor, animated: true)
    XCTAssertFalse(view.editor.isHiddenOrHasHiddenAncestor)
    XCTAssertFalse(tab.tab.terminal!.isHiddenOrHasHiddenAncestor, "開く途中は下の端末を見せる")
    XCTAssertEqual(try XCTUnwrap(view.editor.superview).alphaValue, 1, "濃さの行き先")

    view.show(.tab, animated: true)
    XCTAssertTrue(
      holds(for: Theme.Motion.base / 6) { !view.editor.isHiddenOrHasHiddenAncestor },
      "置き換えられた動きの完了では解けず、閉じる途中のエディター面は見えている")
    XCTAssertEqual(try XCTUnwrap(view.editor.superview).alphaValue, 0)

    pumpMain(until: { view.editor.isHiddenOrHasHiddenAncestor }, timeout: 2, "最後の動きが終わって隠れる")
    XCTAssertFalse(tab.tab.terminal!.isHiddenOrHasHiddenAncestor)
  }

  func testSameValueKeepsTheFadeRunning() {
    let tab = laidOut()
    let window = hosted(tab)
    defer { window.contentView = nil }
    let view = tab.faces.view

    view.show(.editor, animated: true)
    view.show(.editor, animated: false)
    XCTAssertFalse(tab.tab.terminal!.isHiddenOrHasHiddenAncestor, "開く途中のまま下の端末が見えている")
  }

  func testImmediateChangeCutsTheFade() {
    let tab = laidOut()
    let window = hosted(tab)
    defer { window.contentView = nil }
    let view = tab.faces.view

    view.show(.editor, animated: true)
    view.show(.tab, animated: false)
    XCTAssertTrue(view.editor.isHiddenOrHasHiddenAncestor)
  }

  func testPeekKeepsClicksInTheContainer() {
    let tab = laidOut(open: true)
    let window = hosted(tab)
    defer { window.contentView = nil }
    let view = tab.faces.view

    view.show(.peek, animated: false)
    XCTAssertTrue(view.hitTest(NSPoint(x: 500, y: 200)) === view)

    view.show(.editor, animated: true)
    XCTAssertTrue(
      view.hitTest(NSPoint(x: 500, y: 200))?.isDescendant(of: view.editor) == true,
      "戻る途中からエディターへ届く")
  }

  func testClicksFollowTheOpenStateDuringTheFade() throws {
    let tab = laidOut(open: true)
    let window = hosted(tab)
    defer { window.contentView = nil }
    let view = tab.faces.view
    let point = NSPoint(x: 500, y: 200)

    let open = try XCTUnwrap(view.hitTest(point))
    XCTAssertTrue(open.isDescendant(of: view.editor), "開いている間はエディター: \(open)")

    view.show(.tab, animated: true)
    XCTAssertFalse(view.editor.isHiddenOrHasHiddenAncestor, "前提: 閉じる途中でエディター面が見えている")
    let closing = try XCTUnwrap(view.hitTest(point))
    XCTAssertTrue(closing.isDescendant(of: tab.tab.terminal!), "閉じる途中は端末: \(closing)")
  }
}
