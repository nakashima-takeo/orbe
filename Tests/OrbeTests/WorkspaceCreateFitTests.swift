import AppKit
import OrbeTestSupport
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
    let candidates = suggestions(24)
    let keys: [(UInt16, String)] = [(36, "\r"), (48, "\t")]
    for (code, key) in keys {
      let model = WorkspaceCreateModel(path: path)
      model.suggestions = candidates
      var created: [String] = []
      model.onCreate = { path, _ in created.append(path) }
      let (window, threshold) = try mountWithHiddenSuggestions(model)
      send(125, "\u{F701}", to: window)
      XCTAssertEqual(model.highlighted, 0)
      send(code, key, to: window)
      XCTAssertEqual(model.path, path)
      XCTAssertEqual(model.suggestions, candidates)
      if key == "\t" {
        assertEditorVisible(in: try bodyScroll(in: window), text: model.curName)
        send(48, "\u{19}", [.shift], to: window)
      } else {
        XCTAssertEqual(created, [path])
        model.focus()
      }
      awaitCaretAtEnd(window, text: path)
      resize(window, height: threshold)
      let body = try bodyScroll(in: window)
      let (popup, list) = try suggestionViews(in: body)
      XCTAssertEqual(list.bounds.height, SuggestionLayout.rowHeight, accuracy: 0.5)
      XCTAssertEqual(popup.bounds.height, list.bounds.height, accuracy: 0.5)
      send(126, "\u{F700}", to: window)
      XCTAssertEqual(model.highlighted, candidates.count - 1)
      pumpMain(
        until: { self.atBottom(list) && self.visible(popup, in: body) },
        "再表示した候補欄全体と末尾候補の表示")
      send(code, key, to: window)
      XCTAssertEqual(model.path, candidates.last?.fullPath)
      XCTAssertTrue(model.suggestions.isEmpty)
    }
  }

  func testEscapeDismissesFormAndPreservesSuggestionsBelowOneRow() throws {
    let model = WorkspaceCreateModel(path: "~")
    let candidates = suggestions(3)
    model.suggestions = candidates
    var dismissals = 0
    model.onDismiss = { dismissals += 1 }
    let window = try mountWithHiddenSuggestions(model).window
    XCTAssertEqual(model.suggestions, candidates)
    send(53, "\u{1B}", to: window)
    XCTAssertEqual(dismissals, 1)
    XCTAssertEqual(model.suggestions, candidates)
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
  func mountWithHiddenSuggestions(_ model: WorkspaceCreateModel) throws -> (
    window: NSWindow, threshold: CGFloat
  ) {
    let window = mountForm(model, height: 360)
    awaitFieldFocus(window)
    let bodyHeight = try bodyScroll(in: window).bounds.height
    let threshold = window.frame.height - bodyHeight + SuggestionLayout.rowHeight
    resize(window, height: threshold - 1)
    let body = try bodyScroll(in: window)
    XCTAssertGreaterThan(body.bounds.height, 0)
    XCTAssertLessThan(body.bounds.height, SuggestionLayout.rowHeight)
    XCTAssertNil(suggestionPopup(in: body))
    assertEditorVisible(in: body, text: model.path)
    return (window, threshold)
  }

  func checkCloneFailure(collapse: Bool) throws {
    let model = cloneModel()
    let window = mountForm(model, height: 320)
    awaitFieldFocus(window)
    let initialHeight = try XCTUnwrap(bodyScroll(in: window).documentView).bounds.height
    var complete: ((GitFailure?) -> Void)?
    model.onClone = { _, _, done in complete = done }
    model.submit()
    flush(window)
    if collapse {
      resize(window, height: 160)
      XCTAssertTrue(views(NSScrollView.self, in: window.contentView).isEmpty)
    }
    let reason = Array(repeating: "取得失敗", count: 20).joined(separator: "\n")
    try XCTUnwrap(complete)(.reason(reason))
    flush(window)
    if collapse { resize(window, height: 320) }
    let body = try bodyScroll(in: window)
    let document = try XCTUnwrap(body.documentView)
    pumpMain(
      until: { document.bounds.height - initialHeight >= body.contentSize.height },
      "clone 失敗理由による可視域1つ分以上の本文の伸長")
    awaitCaretAtEnd(window, text: model.cloneURL)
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
}
