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
    nextTurn()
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
      {
        tracker.isPinnedToBottom && tracker.scrollLatch?.measureAtBottom() == true
          && tracker.scrollLatch?.isConvergingToBottom == false
      }, "末尾へ移る")
    settle()
  }

  /// `⌘F` で検索バーを開き、語を入れて、結果が届くまで待つ。
  func openSearch(typing needle: String) {
    pressFind()
    type(needle)
    awaitAnswer()
  }

  func pressFind() {
    XCTAssertTrue(window.performKeyEquivalent(with: .key("f")))
    waitFor({ self.focus == .search }, "検索欄に焦点が入る")
  }

  /// 焦点のある欄へ文字を入れる。
  func type(_ text: String) {
    (window.firstResponder as? NSTextView)?.insertText(
      text, replacementRange: NSRange(location: NSNotFound, length: 0))
  }

  func awaitAnswer() {
    waitFor({ self.search.hasAnswer }, "照合の結果が届く")
    settle()
  }

  /// 現在の一致が見えるまで待ち、移動が落ち着いた後も見えていることを確かめる。
  func awaitCurrentMatch(_ label: String, file: StaticString = #filePath, line: UInt = #line) {
    waitFor({ self.isCurrentMatchVisible }, "\(label) の一致が見える")
    settle()
    XCTAssertTrue(isCurrentMatchVisible, "\(label) の一致が見え続ける", file: file, line: line)
  }

  /// 画面に出ている現在の一致の位置。
  var currentMatchLocation: BottomReachLatch.MatchLocation? {
    stream.scrollTracker(for: stream.activeDisplayedSessionId).scrollLatch?
      .currentMatchLocation(of: search)
  }

  /// 現在の一致の文字が、会話にも内側の横スクロールにも切り取られず、検索欄より下に出ているか。
  /// 本番の移動の判定に頼らず、AppKit が返す文字の位置と可視範囲で確かめる。
  private var isCurrentMatchVisible: Bool {
    guard let current = search.current, let location = currentMatchLocation,
      let field = stream.focusCoordinator.searchTextView
    else { return false }
    let view = location.view
    var rect = location.rect
    // SwiftUI の文字の位置は AppKit から引けないので、本番の矩形（一致の行と次の行）のうち一致の行を使う。
    rect.size.height /= 2
    if let textView = view as? NSTextView {
      guard let layout = textView.layoutManager, let container = textView.textContainer,
        let range = matchRange(current.ordinal, in: textView.string)
      else { return false }
      let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
      let origin = textView.textContainerOrigin
      rect = layout.boundingRect(forGlyphRange: glyphs, in: container)
        .offsetBy(dx: origin.x, dy: origin.y)
    }
    return !rect.isEmpty && view.visibleRect.contains(rect.insetBy(dx: 0.5, dy: 0.5))
      && view.convert(rect, to: nil).maxY <= field.convert(field.visibleRect, to: nil).minY
  }

  /// `text` の中で `ordinal` 番目（0 始まり）に現れる、検索欄の語。
  private func matchRange(_ ordinal: Int, in text: String) -> NSRange? {
    let string = text as NSString
    var found = NSRange(location: 0, length: 0)
    for _ in 0...ordinal {
      let start = NSMaxRange(found)
      found = string.range(
        of: search.bar.needle, options: .caseInsensitive,
        range: NSRange(location: start, length: string.length - start))
      guard found.location != NSNotFound else { return nil }
    }
    return found
  }

  /// 会話の下端の中央にポインタを置いて、応答中の回答のリンクの URL を表示する。
  func hoverLinkAtBottom() throws {
    var target: (HarnessInlineLinkTextView, HarnessTextLayoutManager.LinkHitRect)?
    for textView in views(HarnessInlineLinkTextView.self) {
      guard let container = textView.textContainer else { continue }
      let hit = textView.harnessLayoutManager.linkHitRects(
        in: container, origin: textView.textContainerOrigin
      ).first { $0.payload.url.absoluteString == DesignSceneFixtures.harnessSearchLinkURL }
      if let hit { target = (textView, hit) }
    }
    let (textView, hit) = try XCTUnwrap(target)
    let viewport = host.linkHoverViewportRect
    let point = host.convert(NSPoint(x: viewport.midX, y: viewport.minY + 14), to: nil)
    window.pointer = point
    XCTAssertTrue(
      host.linkHoverController.updateHover(
        owner: textView, link: hit.payload, windowPoint: point))
    settle()
  }

  func waitFor(_ condition: () -> Bool, _ message: String) {
    pumpMain(
      until: {
        window.contentView?.layoutSubtreeIfNeeded()
        return condition()
      }, message)
  }

  /// main のキューに積まれた処理と、それに続く画面の更新を済ませる。一致への収束（3 ターン）が終わるのに足りる回数だけ繰り返す。
  func settle() {
    for _ in 0..<6 {
      nextTurn()
      window.contentView?.layoutSubtreeIfNeeded()
    }
  }

  /// 会話のスクロール位置。
  func scrollOffset() throws -> CGFloat {
    try conversationScrollView().contentView.bounds.minY
  }

  /// 会話の全体の高さ。
  func documentHeight() throws -> CGFloat {
    try XCTUnwrap(conversationScrollView().documentView).frame.height
  }

  /// 現在の一致を会話の表示範囲の上端に置くスクロール位置。
  func offsetPuttingCurrentMatchAtTop() throws -> CGFloat {
    let location = try XCTUnwrap(currentMatchLocation)
    return location.view.convert(
      location.rect, to: try conversationScrollView().documentView
    ).minY
  }

  func scroll(to offset: CGFloat) throws {
    let scrollView = try conversationScrollView()
    scrollView.contentView.scroll(to: NSPoint(x: 0, y: offset))
    scrollView.reflectScrolledClipView(scrollView.contentView)
    settle()
    XCTAssertEqual(try scrollOffset(), offset, accuracy: 0.5)
  }

  private func conversationScrollView() throws -> NSScrollView {
    try XCTUnwrap(
      views(NSScrollView.self).max {
        ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0)
      })
  }

  func views<V: NSView>(_ type: V.Type) -> [V] {
    func collect(_ root: NSView) -> [V] {
      ([root as? V].compactMap { $0 }) + root.subviews.flatMap(collect)
    }
    return collect(host)
  }
}
