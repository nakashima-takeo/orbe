import AppKit
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

@MainActor
final class WorkspaceCreateFitTests: PaletteCardWindowTestCase {
  private typealias SuggestionLayout = WorkspaceCreateCard.SuggestionLayout

  func testBodyHeightReservesOnlyTheMeasuredChrome() {
    let cases: [(CGFloat, CGFloat)] = [(80, 0), (111, 0), (111.5, 0.5), (418, 307)]
    for (limit, expected) in cases {
      XCTAssertEqual(
        WorkspaceCreateCard.bodyMaxHeight(maxHeight: limit, chromeHeight: 111), expected)
    }
  }

  func testSuggestionLayoutPrioritizesOneRowOverTheFooter() throws {
    func check(_ body: CGFloat, footer: CGFloat = 26, list: CGFloat, showsFooter: Bool) throws {
      let layout = try XCTUnwrap(SuggestionLayout(bodyMaxHeight: body, footerHeight: footer))
      XCTAssertEqual(layout.listMaxHeight, list)
      XCTAssertEqual(layout.showsFooter, showsFooter)
    }
    let row = SuggestionLayout.rowHeight
    XCTAssertNil(SuggestionLayout(bodyMaxHeight: row - 0.5, footerHeight: 26))
    try check(row, list: row, showsFooter: false)
    try check(row + 25.5, list: row + 25.5, showsFooter: false)
    try check(row + 26, list: row, showsFooter: true)
    try check(167, footer: 42, list: 125, showsFooter: true)
    try check(307, list: 186, showsFooter: true)
  }

  func testOverlayFitsEveryFormAndKeepsItsTopAlignedDuringResize() throws {
    for (name, model) in fitCases() {
      let probe = ChromeProbe()
      let window = mountForm(model, height: 900, probe: probe)
      let natural = try cardFrame(in: window)
      let scroll = try bodyScroll(in: window)
      let chrome = natural.height - scroll.bounds.height
      XCTAssertGreaterThan(chrome, 0, name)
      XCTAssertEqual(probe.height, chrome, accuracy: 0.5, name)
      XCTAssertLessThan(natural.height, 650, name)

      for height in [CGFloat(650), 500, 360, 250, chrome + 60, 160, 100, 360, 900] {
        resize(window, height: height)
        let layout = PaletteOverlay.layout(windowHeight: height, chromeHeight: chrome)
        let card = try cardFrame(in: window)
        let context = "\(name)・窓高 \(height)"
        XCTAssertEqual(probe.height, chrome, accuracy: 0.5, context)
        XCTAssertEqual(height - card.maxY, layout.top, accuracy: 1, context)
        XCTAssertEqual(
          card.height, max(chrome, min(natural.height, layout.maxHeight)), accuracy: 1, context)
        if height >= chrome {
          XCTAssertGreaterThanOrEqual(card.minY, layout.bottom - 1, context)
        }
        if layout.bottom < Theme.Space.bar {
          XCTAssertTrue(views(NSScrollView.self, in: window.contentView).isEmpty, context)
        }
      }
    }
  }

  func testFilteringResetsTheSelectionAndKeepsThePathVisible() throws {
    let parent = TestScratch.caseDir
    for index in 0..<24 {
      try FileManager.default.createDirectory(
        at: parent.appendingPathComponent("dir\(index)"), withIntermediateDirectories: false)
    }
    let prefix = parent.appendingPathComponent("dir").path
    let model = WorkspaceCreateModel(path: prefix)
    model.suggestions = FolderSuggestions.compute(input: prefix)
    let window = mountForm(model, height: 360)
    awaitFieldFocus(window)
    send(126, "\u{F700}", to: window)
    XCTAssertEqual(model.highlighted, 23)
    send(48, "\u{19}", [.shift], to: window)
    send(48, "\u{19}", [.shift], to: window)
    awaitCaretAtEnd(window, text: prefix)
    insertText("1", into: window)
    pumpMain(until: { model.suggestions.count == 11 && model.highlighted == 0 }, "候補の絞り込み")
    flush(window)
    assertEditorVisible(in: try bodyScroll(in: window), text: prefix + "1")
  }

  func testShrinkingBeforeNavigatingSuggestionsKeepsThePathVisible() throws {
    let model = WorkspaceCreateModel(path: "~")
    model.suggestions = suggestions(24)
    let window = mountForm(model, height: 500)
    awaitFieldFocus(window)
    resize(window, height: 300)
    assertEditorVisible(in: try bodyScroll(in: window), text: model.path)
  }

  func testArrowKeysRevealTheOnlySuggestionOnEveryPress() throws {
    let model = WorkspaceCreateModel(path: "~")
    model.suggestions = suggestions(1)
    let window = mountForm(model, height: 250)
    awaitFieldFocus(window)
    let body = try bodyScroll(in: window)
    let popup = try XCTUnwrap(suggestionPopup(in: body))
    let keys: [(UInt16, String)] = [(126, "\u{F700}"), (125, "\u{F701}")]
    for flags: NSEvent.ModifierFlags in [[], [.command]] {
      for (code, key) in keys {
        send(48, "\u{19}", [.shift], to: window)
        send(48, "\u{19}", [.shift], to: window)
        assertEditorVisible(in: body, text: model.path)
        XCTAssertFalse(visible(popup, in: body))
        send(code, key, flags, to: window)
        XCTAssertEqual(model.highlighted, 0)
        pumpMain(until: { self.visible(popup, in: body) }, "選択番号が同じ候補の表示")
      }
    }
  }

  func testHighlightKeepsTheLastSuggestionVisibleInBothScrollViews() throws {
    for height in [CGFloat(500), 360] {
      let model = WorkspaceCreateModel(path: "~")
      let window = mountForm(model, height: height)
      awaitFieldFocus(window)
      model.suggestions = suggestions(24)
      flush(window)
      let body = try bodyScroll(in: window)
      assertEditorVisible(in: body, text: model.path)
      let (popup, list) = try suggestionViews(in: body)
      XCTAssertGreaterThan(popup.bounds.height, list.bounds.height)
      send(126, "\u{F700}", to: window)
      XCTAssertEqual(model.highlighted, model.suggestions.count - 1)
      func selectionVisible() -> Bool { atBottom(list) && visible(popup, in: body) }
      pumpMain(until: selectionVisible, "候補欄全体と末尾候補の表示")
      resize(window, height: 300)
      pumpMain(until: selectionVisible, "縮小後の候補欄全体と末尾候補の表示")
    }
  }

  func testHiddenSuggestionsLeaveFormKeysActiveAndResumeAtOneRow() throws {
    let path = TestScratch.caseDir.path
    let keys: [(UInt16, String)] = [(36, "\r"), (48, "\t")]
    for (code, key) in keys {
      let model = WorkspaceCreateModel(path: path)
      model.suggestions = suggestions(24)
      var created: [String] = []
      model.onCreate = { path, _ in created.append(path) }
      let window = mountForm(model, height: 360)
      awaitFieldFocus(window)
      let body = try bodyScroll(in: window)
      let threshold = window.frame.height - body.bounds.height + SuggestionLayout.rowHeight
      resize(window, height: threshold - 1)
      XCTAssertNil(suggestionPopup(in: body))
      assertEditorVisible(in: body, text: path)
      send(125, "\u{F701}", to: window)
      XCTAssertEqual(model.highlighted, 0)
      send(code, key, to: window)
      XCTAssertEqual(model.path, path)
      XCTAssertEqual(model.suggestions.count, 24)
      if key == "\t" {
        assertEditorVisible(in: body, text: model.curName)
        send(48, "\u{19}", [.shift], to: window)
      } else {
        XCTAssertEqual(created, [path])
        model.focus()
      }
      awaitCaretAtEnd(window, text: path)
      resize(window, height: threshold)
      let (popup, list) = try suggestionViews(in: body)
      XCTAssertEqual(list.bounds.height, SuggestionLayout.rowHeight, accuracy: 0.5)
      XCTAssertEqual(popup.bounds.height, list.bounds.height, accuracy: 0.5)
      send(125, "\u{F701}", to: window)
      XCTAssertEqual(model.highlighted, 1)
      pumpMain(until: { self.visible(popup, in: body) }, "候補1行の表示")
      send(code, key, to: window)
      XCTAssertEqual(model.path, "/dir1")
      XCTAssertTrue(model.suggestions.isEmpty)
    }
  }

  func testEscapeClosesSuggestionsBeforeDismissingTheVisibleForm() throws {
    let model = WorkspaceCreateModel(path: "~")
    var dismissals = 0
    model.onDismiss = { dismissals += 1 }
    let window = mountForm(model, height: 300)
    awaitFieldFocus(window)
    model.suggestions = suggestions(24)
    flush(window)
    send(126, "\u{F700}", to: window)
    send(53, "\u{1B}", to: window)
    XCTAssertTrue(model.suggestions.isEmpty)
    XCTAssertEqual(dismissals, 0)
    assertEditorVisible(in: try bodyScroll(in: window), text: model.path)
    send(53, "\u{1B}", to: window)
    XCTAssertEqual(dismissals, 1)
  }

  func testTabScrollsToTheFieldAndExpansionRestoresTheFirstCaret() throws {
    for model in [WorkspaceCreateModel(path: "~"), cloneModel()] {
      let window = mountForm(model, height: 320)
      let first = model.source == .folder ? model.path : model.cloneURL
      let next = model.source == .folder ? model.curName : model.cloneDir
      awaitFieldFocus(window)
      let body = try bodyScroll(in: window)
      send(48, "\t", to: window)
      assertEditorVisible(in: body, text: next)
      send(48, "\u{19}", [.shift], to: window)
      assertEditorVisible(in: body, text: first)
      send(48, "\t", to: window)
      resize(window, height: 160)
      XCTAssertFalse(window.firstResponder is NSTextView)
      resize(window, height: 360)
      awaitCaretAtEnd(window, text: first)
    }
  }

  func testEscapeDismissesCollapsedCardEvenWithSuggestions() {
    let model = WorkspaceCreateModel(path: "~")
    model.suggestions = suggestions(3)
    var dismissals = 0
    model.onDismiss = { dismissals += 1 }
    let window = mountForm(model, height: 160)
    XCTAssertFalse(window.firstResponder is NSTextView)
    send(53, "\u{1B}", to: window)
    XCTAssertEqual(dismissals, 1)
    XCTAssertEqual(model.suggestions.count, 3)
  }

  func testCollapsedCloneIgnoresEscapeOnlyWhileRunning() throws {
    let model = cloneModel()
    var complete: ((GitFailure?) -> Void)?
    model.onClone = { _, _, done in complete = done }
    var dismissals = 0
    model.onDismiss = { dismissals += 1 }
    model.submit()
    let window = mountForm(model, height: 100)
    send(53, "\u{1B}", to: window)
    XCTAssertEqual(dismissals, 0)
    try XCTUnwrap(complete)(.reason("取得失敗"))
    flush(window)
    send(53, "\u{1B}", to: window)
    XCTAssertEqual(dismissals, 1)
  }

  func testCollapsedCloneFailureRemainsVisibleAfterRestoringURLFocus() throws {
    try checkCloneFailure(collapse: true)
  }

  func testCloneFailureRemainsVisibleAfterRestoringURLFocus() throws {
    try checkCloneFailure(collapse: false)
  }
}

private extension WorkspaceCreateFitTests {
  func checkCloneFailure(collapse: Bool) throws {
    let model = cloneModel()
    let window = mountForm(model, height: 320)
    awaitFieldFocus(window)
    var complete: ((GitFailure?) -> Void)?
    model.onClone = { _, _, done in complete = done }
    model.submit()
    flush(window)
    if collapse {
      resize(window, height: 160)
      XCTAssertTrue(views(NSScrollView.self, in: window.contentView).isEmpty)
    }
    try XCTUnwrap(complete)(.reason(String(repeating: "取得失敗\n", count: 12)))
    flush(window)
    if collapse { resize(window, height: 320) }
    awaitCaretAtEnd(window, text: model.cloneURL)
    let body = try bodyScroll(in: window)
    pumpMain(until: { self.atBottom(body) }, "エラー末尾の表示")
    flush(window)
    XCTAssertTrue(
      holds(for: 0.1) {
        (window.firstResponder as? NSTextView)?.string == model.cloneURL && self.atBottom(body)
      }, "URL 欄のフォーカスとエラー末尾の表示維持")
    if collapse {
      send(48, "\t", to: window)
      assertEditorVisible(in: body, text: model.cloneDir)
      send(48, "\u{19}", [.shift], to: window)
      assertEditorVisible(in: body, text: model.cloneURL)
    } else {
      let edited = model.cloneURL + "x"
      insertText("x", into: window)
      assertEditorVisible(in: body, text: edited)
    }
  }

  func fitCases() -> [(String, WorkspaceCreateModel)] {
    let few = WorkspaceCreateModel(path: "~")
    few.suggestions = suggestions(3)
    let many = WorkspaceCreateModel(path: "~")
    many.suggestions = suggestions(24)
    let waiting = cloneModel()
    waiting.submit()
    let failed = cloneModel()
    failed.onClone = { _, _, done in done(.reason("取得失敗\nリポジトリへの接続失敗\n認証エラー")) }
    failed.submit()
    return [
      ("候補なし", WorkspaceCreateModel(path: "~")), ("候補3件", few), ("候補24件", many),
      ("clone 入力", cloneModel()), ("clone 実行中", waiting), ("clone 失敗", failed),
    ]
  }

  func suggestions(_ count: Int) -> [FolderSuggestion] {
    (0..<count).map { FolderSuggestion(name: "dir\($0)", fullPath: "/dir\($0)", isRepo: false) }
  }

  func cloneModel() -> WorkspaceCreateModel {
    let model = WorkspaceCreateModel(path: TestScratch.caseDir.path)
    model.setSource(.clone)
    model.setCloneURL("git@example.com:owner/project.git")
    return model
  }

  @MainActor final class ChromeProbe {
    var height: CGFloat = 0
  }

  func mountForm(
    _ model: WorkspaceCreateModel, height: CGFloat, probe: ChromeProbe? = nil
  ) -> NSWindow {
    let content = NSHostingView(
      rootView: WorkspaceCreateOverlay(model: model)
        .onPreferenceChange(ChromeHeightKey.self) { probe?.height = $0 })
    content.sizingOptions = []
    let window = host(content, size: NSSize(width: 800, height: height))
    flush(window)
    return window
  }

  func resize(_ window: NSWindow, height: CGFloat) {
    window.setContentSize(NSSize(width: 800, height: height))
    flush(window)
  }

  func views<V: NSView>(_ type: V.Type, in root: NSView?) -> [V] {
    guard let root else { return [] }
    return ([root as? V].compactMap { $0 }) + root.subviews.flatMap { views(type, in: $0) }
  }

  func cardFrame(in window: NSWindow) throws -> NSRect {
    let panels = views(NSVisualEffectView.self, in: window.contentView)
    let card = try XCTUnwrap(
      panels.first { $0.material == .hudWindow && $0.bounds.width == PaletteOverlay.cardWidth })
    return card.convert(card.bounds, to: nil)
  }

  func bodyScroll(in window: NSWindow) throws -> NSScrollView {
    let scrolls = views(NSScrollView.self, in: window.contentView)
    return try XCTUnwrap(scrolls.first { $0.bounds.width == PaletteOverlay.cardWidth })
  }

  func suggestionPopup(in body: NSScrollView) -> NSVisualEffectView? {
    views(NSVisualEffectView.self, in: body).first { $0.material == .menu }
  }

  func suggestionViews(in body: NSScrollView) throws -> (NSVisualEffectView, NSScrollView) {
    let popup = try XCTUnwrap(suggestionPopup(in: body))
    let scrolls = views(NSScrollView.self, in: body.documentView)
    return (popup, try XCTUnwrap(scrolls.first { $0.bounds.width == popup.bounds.width }))
  }

  func visible(_ view: NSView, in body: NSScrollView) -> Bool {
    let frame = view.convert(view.bounds, to: body)
    return frame.minY >= body.bounds.minY - 1 && frame.maxY <= body.bounds.maxY + 1
  }

  func awaitCaretAtEnd(_ window: NSWindow, text: String) {
    pumpMain(
      until: {
        guard let editor = window.firstResponder as? NSTextView else { return false }
        return editor.string == text
          && editor.selectedRange() == NSRange(location: text.utf16.count, length: 0)
      }, "入力欄の末尾へのキャレット配置")
    flush(window)
  }

  func assertEditorVisible(
    in body: NSScrollView, text: String, file: StaticString = #filePath, line: UInt = #line
  ) {
    pumpMain(
      until: {
        guard let editor = body.window?.firstResponder as? NSTextView else { return false }
        return editor.string == text && self.visible(editor, in: body)
      }, "フォーカスのある入力欄の表示", file: file, line: line)
  }

  func atBottom(_ scroll: NSScrollView) -> Bool {
    guard let document = scroll.documentView else { return false }
    guard document.bounds.height > scroll.contentSize.height else { return false }
    let visible = scroll.documentVisibleRect
    return document.isFlipped
      ? visible.maxY >= document.bounds.maxY - 1 : visible.minY <= document.bounds.minY + 1
  }
}
