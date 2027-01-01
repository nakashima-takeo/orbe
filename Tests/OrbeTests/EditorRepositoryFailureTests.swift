import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class EditorRepositoryFailureTests: OrbeTestCase {
  private var queriesRoot: URL { Bundle(for: Self.self).bundleURL.deletingLastPathComponent() }

  private func host(_ pane: EditorPaneView) -> NSWindow {
    let window = holdUntilTestEnds(
      OrbeWindowFake(
        contentRect: NSRect(x: 0, y: 0, width: 900, height: 400), styleMask: [.borderless],
        backing: .buffered, defer: false))
    window.contentView = pane
    pane.layoutSubtreeIfNeeded()
    placeOffscreen(window)
    return window
  }

  private func visibleNodes(in window: NSWindow) throws -> [AXNode] {
    try accessibilityNodes(in: window, includingSubviews: false)
  }

  private func pressRefresh(of pane: EditorPaneView, in window: NSWindow) throws {
    let title = pane.localization.string(.editorScmRefresh)
    let body = window.convertToScreen(pane.convert(pane.bodyRect, to: nil))
    let nodes = try visibleNodes(in: window).filter { body.contains($0.frame) }
    let button = try XCTUnwrap(findButton(titled: title, in: nodes), "本体に「\(title)」が無い")
    let frame = pane.convert(window.convertFromScreen(button.frame), from: nil)
    try click(pane, at: NSPoint(x: frame.midX, y: frame.midY))
  }

  private func waitForReason(_ prefix: String, in window: NSWindow) {
    pumpMain(
      until: {
        (try? self.visibleNodes(in: window))?.contains {
          $0.role == .staticText && $0.stringValue?.hasPrefix(prefix) == true
        } == true
      }, "「\(prefix)」で始まる理由が出ない")
  }

  func testTheChangesScreenShowsTheLatestReasonUntilTheRepositoryIsOpened() throws {
    enableSwiftUIAccessibility()
    let scene = try ScmFixtures.scene(queriesRoot: queriesRoot, in: TestScratch.caseDir)
    defer { scene.cleanup() }
    try scene.git.makeUnreadable()
    let window = host(scene.pane)
    waitForReason("fatal: invalid gitfile format: ", in: window)

    try Data("gitdir: \n".utf8).write(to: scene.directory.appendingPathComponent(".git"))
    try pressRefresh(of: scene.pane, in: window)
    waitForReason("fatal: no path in gitfile: ", in: window)

    try scene.git.makeReadable()
    try pressRefresh(of: scene.pane, in: window)
    pumpMain(until: { scene.isReady }, "再読込で変更の一覧にならない")
  }

  func testThePullRequestScreenShowsTheReasonAndReadsTheRepositoryAgain() throws {
    enableSwiftUIAccessibility()
    let scene = try PrFixtures.scene(queriesRoot: queriesRoot, in: TestScratch.caseDir)
    defer { scene.cleanup() }
    let git = FixtureGit(directory: scene.directory)
    try git.makeUnreadable()
    let window = host(scene.pane)
    waitForReason("fatal: invalid gitfile format: ", in: window)

    try git.makeReadable()
    try pressRefresh(of: scene.pane, in: window)
    pumpMain(until: { scene.panel.state?.content != nil }, "再読込しても PR 画面の中身が出ない")
    XCTAssertNotNil(scene.pane.scm.opening?.repo, "変更画面にも、開き直した結果が届く")
  }
}
