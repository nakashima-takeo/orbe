import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

/// PR の差分の中の欄と循環のキー——欄に焦点がある間、Tab・⇧Tab は画面を切り替えず（欄の入力になる）、⌃Tab は切り替える。キーはアプリの
/// 配送の口（`NSApp.sendEvent`）から送り、面のイベントモニターを通す。確かめるのは画面が切り替わるかどうかだけ。
///
/// 壊れると何が起きるか: 返信を書いている途中で Tab を押すと、PR の画面から Files の画面へ移ってしまい、字下げできない。
extension EditorDiffTests {
  /// 返信欄に焦点があれば、Tab・⇧Tab では PR の画面のままで、⌃Tab で Files へ切り替わる。
  func testTabInAPullRequestFieldStaysOnTheScreenAndControlTabStillCycles() throws {
    let remote = Remote()
    remote.threads = [
      GitHubPullRequestReview.Thread(
        id: "T", path: "a.txt", lines: .at(.new, 3), isResolved: false, canReply: true,
        canResolve: true, canUnresolve: false,
        comments: [
          .init(id: "C", author: "you", body: "本文", createdAt: Date(), isPending: false)
        ])
    ]
    let opened = try commentedTab(remote)
    let editor = opened.tab.group.editor
    let surface = try engine(opened.diff.newSurface)
    let window = try XCTUnwrap(surface.placed.view.window)
    let zone = try XCTUnwrap(opened.diff.comments?.zone(thread: "T"))
    pumpMain(until: { surface.rows.block(ofZone: ObjectIdentifier(zone)) != nil }, "スレッドが置かれる")
    window.makeFirstResponder(surface.placed.view)
    surface.focus(zone.composer.field)

    press("\t", in: window)
    XCTAssertEqual(editor.screen, .pullRequest, "返信欄の Tab は欄へ")
    press("\u{19}", .shift, in: window)
    XCTAssertEqual(editor.screen, .pullRequest, "返信欄の ⇧Tab は欄へ")
    press("\t", .control, in: window)
    XCTAssertEqual(editor.screen, .files, "⌃Tab は返信欄からでも切り替える")
  }

  /// キー `chars` を、アプリの配送の口から窓 `window` へ送る。
  private func press(
    _ chars: String, _ flags: NSEvent.ModifierFlags = [], in window: NSWindow
  ) {
    NSApp.sendEvent(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: flags,
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
        context: nil, characters: chars, charactersIgnoringModifiers: chars, isARepeat: false,
        keyCode: 0)!)
  }
}
