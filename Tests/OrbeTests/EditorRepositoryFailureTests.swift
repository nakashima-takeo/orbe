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

  private func pressRefresh(of pane: EditorPaneView, in window: NSWindow) throws {
    let title = pane.localization.string(.editorScmRefresh)
    let button = try XCTUnwrap(
      findButton(titled: title, in: try accessibilityNodes(in: window)), "「\(title)」が無い")
    let frame = pane.convert(window.convertFromScreen(button.frame), from: nil)
    try click(pane, at: NSPoint(x: frame.midX, y: frame.midY))
  }

  func testTheChangesScreenShowsTheReasonAndReadsTheRepositoryAgain() throws {
    enableSwiftUIAccessibility()
    let scene = try ScmFixtures.scene(queriesRoot: queriesRoot, in: TestScratch.caseDir)
    defer { scene.cleanup() }
    try scene.git.makeUnreadable()
    let window = host(scene.pane)
    pumpMain(until: { scene.panel.isUnavailable }, "調べ終わらない")
    let texts = try accessibilityStaticTexts(in: window)
    XCTAssertTrue(
      texts.contains { $0.hasPrefix("fatal: invalid gitfile format: ") }, "\(texts)")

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
    pumpMain(until: { scene.panel.pullRequest.answer != .reading }, "調べ終わらない")
    let texts = try accessibilityStaticTexts(in: window)
    XCTAssertTrue(
      texts.contains { $0.hasPrefix("fatal: invalid gitfile format: ") }, "\(texts)")

    try git.makeReadable()
    try pressRefresh(of: scene.pane, in: window)
    pumpMain(until: { scene.panel.state?.content != nil }, "再読込で PR にならない")
  }
}
