import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

extension EditorDiffTests {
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
