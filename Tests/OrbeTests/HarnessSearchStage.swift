import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 実 `WindowController` のハーネスタブへ見本の会話を映し、会話内検索をキーで動かす土台。
@MainActor
final class HarnessSearchStage {
  let window: OffscreenOrbeWindowFake
  let host: HarnessTabHostView
  let stream: HarnessStreamModel
  private let controller: WindowController

  var search: HarnessStreamSearchModel { stream.search }
  var focus: HarnessFocusCoordinator.ActiveFocus { stream.focusCoordinator.activeFocus }

  init(source: HarnessStreamModel.PreviewSource, size: NSSize, dark: Bool = true) throws {
    let dir = TestScratch.caseDir.path
    AppStatePersistence.save(AppStateFile(preferredLanguage: Language.ja.rawValue))
    let state = WorkspacesFile(
      version: WorkspacePersistence.version, activeWorkspace: 0,
      workspaces: [
        WorkspaceState(name: "main", rootPath: dir, activeTab: 0, tabs: [.terminal(cwd: dir)])
      ])
    try JSONEncoder().encode(state).write(to: try XCTUnwrap(WorkspacePersistence.fileURL))

    let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    window = OffscreenOrbeWindowFake(
      contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered,
      defer: false)
    window.appearance = appearance
    controller = WindowController(window: window)
    window.contentView?.appearance = appearance
    window.isKey = true

    let opened = try XCTUnwrap(
      controller.openHarnessTab(workspaceIndex: 0, cwd: dir, selects: true))
    let body = try XCTUnwrap(controller.controlResolveTab(opened.tabId)?.harnessBody)
    body.cancelResumeTask()
    host = body.hostView
    stream = try XCTUnwrap(body.hostView.streamModel)
    show(source)
    host.focus(in: window)
    waitFor({ self.focus == .composer || self.focus == .dock }, "会話に焦点が入る")
  }

  func tearDown() {
    host.teardownLinkHover()
    controller.finalizeHarnessForTermination()
    window.contentView = nil
    RunLoop.current.run(until: Date().addingTimeInterval(0.02))
  }

  func show(_ source: HarnessStreamModel.PreviewSource) {
    stream.previewSource = source
    stream.reloadAll()
    settle()
  }

  /// 会話の末尾へ移り、追従を始める。
  func scrollToBottom() {
    XCTAssertTrue(window.performKeyEquivalent(with: .specialKey(.downArrow, .command)))
    let tracker = stream.scrollTracker(for: stream.activeDisplayedSessionId)
    waitFor(
      { tracker.isPinnedToBottom && tracker.scrollLatch?.measureAtBottom() == true }, "末尾へ移る")
    settle(0.3)
  }

  /// `⌘F` で検索バーを開き、語を入れて、結果が届くまで待つ。
  func openSearch(typing needle: String) {
    XCTAssertTrue(window.performKeyEquivalent(with: .key("f")))
    waitFor({ self.focus == .search }, "検索欄に焦点が入る")
    stream.focusCoordinator.searchTextView?.insertText(
      needle, replacementRange: NSRange(location: NSNotFound, length: 0))
    awaitAnswer()
  }

  func awaitAnswer() {
    waitFor({ self.search.hasAnswer }, "照合の結果が届く")
    settle()
  }

  func awaitCurrentMatch(_ label: String) {
    waitFor(
      {
        self.stream.scrollTracker(for: self.stream.activeDisplayedSessionId).scrollLatch?
          .showsCurrentMatch(of: self.search) == true
      }, "\(label) の一致が見える")
    settle()
  }

  func waitFor(_ condition: () -> Bool, _ message: String) {
    pumpMain(
      until: {
        window.contentView?.layoutSubtreeIfNeeded()
        return condition()
      }, message)
  }

  func settle(_ seconds: TimeInterval = 0.1) {
    window.contentView?.layoutSubtreeIfNeeded()
    RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    window.contentView?.layoutSubtreeIfNeeded()
  }

  /// 会話のスクロール位置。
  func scrollOffset() throws -> CGFloat {
    let outermost = try XCTUnwrap(
      views(NSScrollView.self).max {
        ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0)
      })
    return outermost.contentView.bounds.minY
  }

  func views<V: NSView>(_ type: V.Type) -> [V] {
    func collect(_ root: NSView) -> [V] {
      ([root as? V].compactMap { $0 }) + root.subviews.flatMap(collect)
    }
    return collect(host)
  }
}
