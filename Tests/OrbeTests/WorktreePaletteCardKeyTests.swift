import AppKit
import SwiftUI
import XCTest

@testable import Orbe

@MainActor
final class WorktreePaletteCardKeyTests: PaletteCardWindowTestCase {

  func mount(_ model: WorktreePaletteModel) -> NSWindow {
    let window = host(
      NSHostingView(rootView: WorktreePaletteCard(model: model, maxHeight: 580).frame(width: 768)),
      size: NSSize(width: 800, height: 580))
    awaitFieldFocus(window)
    return window
  }

  private func sendTab(shift: Bool, to window: NSWindow) {
    send(48, shift ? "\u{19}" : "\t", shift ? [.shift] : [], to: window)
  }

  func testCleanShortcutsExecuteWhenTheFooterButtonsAreCollapsed() throws {
    enableSwiftUIAccessibility()
    let l10n = LocalizationStore(language: .ja)
    for model in [
      DesignSceneFixtures.worktreeCleanModel(),
      DesignSceneFixtures.worktreeCleanMultiFailureModel(),
    ] {
      let selecting = model.clean.phase == .selecting
      let width: CGFloat = selecting ? 240 : 388
      let expected =
        selecting
        ? model.clean.requests().map(\.path)
        : model.clean.failedIndices.compactMap { model.clean.run?.requests[$0].path }
      let label =
        selecting
        ? WorktreeCleanFooterCenter.executeLabel(model: model.clean, l10n: l10n)
        : l10n.string(.worktreeCleanRetryAll)
      var executions: [[String]] = []
      model.onCleanExecute = { requests, _ in executions.append(requests.map(\.path)) }
      let card = WorktreePaletteCard(model: model, maxHeight: 580)
        .frame(width: width)
        .environment(\.localization, l10n)
      let window = host(
        NSHostingView(rootView: card), size: NSSize(width: width + 32, height: 580))
      let nodes = try accessibilityNodes(in: window)
      XCTAssertTrue(nodes.contains { $0.role == .staticText })
      let buttons = nodes.filter { $0.role == .button }
      XCTAssertFalse(
        buttons.contains { $0.label?.contains(label) == true || $0.title?.contains(label) == true })
      send(36, "\r", selecting ? .command : [], to: window)
      XCTAssertFalse(expected.isEmpty)
      XCTAssertEqual(executions, [expected])
      XCTAssertEqual(model.clean.phase, .deleting)
    }
  }

  func testAnUnreadableRepositoryShowsTheReasonAndRetriesFromTheButtonInANarrowWindow() throws {
    enableSwiftUIAccessibility()
    for language in Language.allCases {
      let l10n = LocalizationStore(language: language)
      let model = DesignSceneFixtures.worktreePaletteModel(from: .failed(.timedOut))
      var retries = 0
      model.onRetryOpening = { retries += 1 }
      let card = WorktreePaletteCard(model: model, maxHeight: 580)
        .frame(width: 388)
        .environment(\.localization, l10n)
      let window = host(NSHostingView(rootView: card), size: NSSize(width: 420, height: 580))
      let texts = try accessibilityStaticTexts(in: window)
      for text in [l10n.string(.worktreePaletteErrNotGitRepo), GitFailure.timedOut.text(l10n)] {
        XCTAssertTrue(texts.contains(text), "「\(text)」が無い: \(texts)")
      }

      let label = l10n.string(.worktreePaletteHintRetry)
      let buttons = try accessibilityNodes(in: window).filter { $0.role == .button }
      let names = buttons.map { [$0.label, $0.title].compactMap { $0 }.joined(separator: " ") }
      let index = try XCTUnwrap(
        names.firstIndex { $0.contains(label) && $0.contains("↵") }, "\(names)")
      XCTAssertTrue(buttons[index].performPress())
      XCTAssertEqual(retries, 1)
      XCTAssertEqual(model.source, .loading)
    }
  }

  func testBasePickerFiltersInTheSameFieldAndReturnsWithThePickedBase() {
    let model = DesignSceneFixtures.worktreePaletteNewBranchModel()
    let window = mount(model)
    for _ in 0..<3 { sendTab(shift: true, to: window) }
    XCTAssertEqual(model.selectedBaseChoice?.role, .other, "前提: ⇧⇥ で「ほか…」に止まった")

    send(36, "\r", to: window)
    XCTAssertEqual(model.mode, .basePicker, "「ほか…」の ↵ でベースを選ぶ画面を開く")
    type("session", into: window)
    XCTAssertEqual(model.basePicker?.query, "session", "キー入力はベースの絞り込みに入る")
    XCTAssertEqual(model.query, "feat/base-picker", "一覧の入力は書き換わらない")
    XCTAssertEqual(model.basePicker?.items.map(\.name), ["origin/feat/session-restore"])

    send(36, "\r", to: window)

    XCTAssertEqual(model.mode, .list, "決めると一覧へ戻る")
    XCTAssertEqual(model.selectedBaseChoice?.role, .picked)
    XCTAssertEqual(model.selectedBaseChoice?.name, "origin/feat/session-restore")
    XCTAssertEqual(model.query, "feat/base-picker")
    sendTab(shift: true, to: window)
    XCTAssertEqual(model.selectedBaseChoice?.role, .other, "戻った後も入力欄が ⇧⇥ を受ける")
  }

  func testEnterInTheBasePickerDecidesTheCandidateUnderTheCursor() {
    let model = DesignSceneFixtures.worktreePaletteBasePickerModel()
    let window = mount(model)
    type("origin", into: window)
    send(125, "\u{F701}", to: window)
    XCTAssertEqual(
      model.basePicker?.selectedItem?.name, "origin/main", "前提: ↓ でカーソルが動いた")

    send(36, "\r", to: window)

    XCTAssertEqual(model.selectedBaseChoice?.name, "origin/main")
  }

  func testKeysGoToTheCleanListInCleanAndBackToTheFieldOutsideIt() throws {
    let model = DesignSceneFixtures.worktreePaletteModel()
    model.classification = DesignSceneFixtures.cleanRows
    let window = mount(model)
    let row = try XCTUnwrap(model.clean.cursorRow)
    let wasChecked = model.clean.isChecked(row)

    send(33, "[", .command, to: window)
    XCTAssertEqual(model.mode, .clean, "前提: 左レールの先頭のカテゴリ「すべて」で ⌘[ を押すと、末尾の掃除へ回り込む")
    send(49, " ", to: window)
    type("a", into: window)

    XCTAssertNotEqual(model.clean.isChecked(row), wasChecked, "space は行のチェックを切り替える")
    XCTAssertEqual(model.query, "", "掃除の間は検索欄に文字が入らない")

    send(30, "]", .command, to: window)
    XCTAssertEqual(model.mode, .list, "前提: ⌘] で掃除を出る")
    type("y", into: window)
    XCTAssertEqual(model.query, "y", "掃除を出ると打鍵は検索欄に入る")
  }

  func testTypingAfterLeavingCleanAppendsToTheKeptQuery() {
    let model = DesignSceneFixtures.worktreePaletteModel()
    model.classification = DesignSceneFixtures.cleanRows
    let window = mount(model)
    type("feat", into: window)

    send(33, "[", .command, to: window)
    XCTAssertEqual(model.mode, .clean, "前提: ⌘[ で掃除へ移る")
    send(30, "]", .command, to: window)
    XCTAssertEqual(model.mode, .list, "前提: ⌘] で掃除を出る")
    type("y", into: window)

    XCTAssertEqual(model.query, "featy")
  }

  private func type(_ text: String, into window: NSWindow) {
    for character in text { send(0, String(character), to: window) }
  }

  func testEnterKeyRepeatAloneInTheListDoesNotExecute() {
    let model = DesignSceneFixtures.worktreePaletteModel()
    var executed: [WorktreeDestination] = []
    model.onExecute = { destination, _ in executed.append(destination) }
    let window = mount(model)

    send(36, "\r", repeating: true, to: window)
    send(36, "\r", repeating: true, to: window)
    XCTAssertEqual(executed, [])

    send(36, "\r", to: window)
    XCTAssertEqual(executed.count, 1)
  }

  func testClickingEmptyListAreaReturnsToListWithoutBreakingOpenInBrowser() throws {
    let model = DesignSceneFixtures.worktreePaletteIssuesModel()
    var opened: [URL] = []
    model.onOpenURL = { opened.append($0) }
    let window = mount(model)
    placeOffscreen(window)
    XCTAssertGreaterThan(model.items.count, 1, "前提: 複数行がある状態で非選択行のボタンを試す")

    let content = try XCTUnwrap(window.contentView)
    model.move(1)
    XCTAssertEqual(model.selected, 1, "前提: 2 行目を選択中")
    model.focusFilter(.assigned)
    flush(window)
    let initialScroll = try XCTUnwrap(firstScrollView(in: content))
    let initialFrame = initialScroll.convert(initialScroll.bounds, to: nil)
    let openButtonPoint = NSPoint(x: initialFrame.maxX - 25, y: initialFrame.maxY - 20)
    click(openButtonPoint, in: window)
    XCTAssertEqual(opened.map(\.lastPathComponent), ["221"], "クリックした 1 行目の URL を開く")
    XCTAssertEqual(model.activePane, .filter(.assigned), "ブラウザで開くはペインを動かさない")
    XCTAssertEqual(model.selected, 1, "非選択行のブラウザで開くは選択を動かさない")

    type("221", into: window)
    XCTAssertEqual(model.items.count, 1, "前提: 1 行に絞られている")
    let scrollView = try XCTUnwrap(firstScrollView(in: content))
    let frame = scrollView.convert(scrollView.bounds, to: nil)

    model.focusFilter(.assigned)
    flush(window)
    click(NSPoint(x: frame.midX, y: frame.minY + 12), in: window)
    XCTAssertEqual(model.activePane, .list, "1 行時の下側余白クリックでフィルターから一覧へ戻る")

    model.focusRail()
    flush(window)
    click(NSPoint(x: frame.midX + 40, y: frame.minY + 12), in: window)
    XCTAssertEqual(model.activePane, .list, "1 行時の下側余白クリックで左レールから一覧へ戻る")

    model.query = "worktree"
    model.onQueryChanged()
    model.toggleFilter(.assigned)
    XCTAssertTrue(model.items.isEmpty, "前提: 絞り込みで 0 件")
    model.focusFilter(.assigned)
    flush(window)
    click(NSPoint(x: frame.midX - 40, y: frame.minY + 12), in: window)
    XCTAssertEqual(model.activePane, .list, "0 行時の下側余白クリックでフィルターから一覧へ戻る")
  }

  func testEnterOnFilterAndRailPreservesCaretAndAppendsTyping() throws {
    let model = DesignSceneFixtures.worktreePaletteIssuesModel()
    let window = mount(model)
    type("22", into: window)
    let editor = try XCTUnwrap(window.firstResponder as? NSTextView)
    XCTAssertEqual(editor.selectedRange(), NSRange(location: 2, length: 0), "前提: キャレットが末尾")

    send(126, "\u{F700}", to: window)
    XCTAssertEqual(model.activePane, .filter(.assigned), "前提: ↑ でフィルターへ移る")
    send(36, "\r", repeating: true, to: window)
    XCTAssertTrue(model.issueFilters.isEmpty, "リピートでは切り替わらない")
    send(36, "\r", to: window)
    XCTAssertEqual(model.issueFilters, [.assigned], "無修飾 ↵ でチップが切り替わる")
    XCTAssertEqual(model.activePane, .filter(.assigned))
    XCTAssertEqual(editor.selectedRange(), NSRange(location: 2, length: 0), "全選択されない")
    type("1", into: window)
    XCTAssertEqual(model.query, "221", "直後の打鍵が上書きでなく追記される")

    send(51, "\u{08}", to: window)
    XCTAssertEqual(model.query, "22", "前提: Backspace で 22 に戻す")
    send(126, "\u{F700}", to: window)
    send(123, "\u{F702}", to: window)
    XCTAssertEqual(model.activePane, .rail, "前提: フィルター先頭から ← で左レールへ移る")
    send(36, "\r", to: window)
    XCTAssertEqual(model.activePane, .list, "左レールの無修飾 ↵ で一覧へ戻る")
    XCTAssertEqual(editor.selectedRange(), NSRange(location: 2, length: 0), "全選択されない")
    type("1", into: window)
    XCTAssertEqual(model.query, "221", "直後の打鍵が上書きでなく追記される")
  }

  func testFilterSpaceAndProgrammaticQueryKeepFilterUntilFieldClickReturnsToList() throws {
    let model = DesignSceneFixtures.worktreePaletteIssuesModel()
    let window = mount(model)
    placeOffscreen(window)
    let content = try XCTUnwrap(window.contentView)

    type("22", into: window)
    send(126, "\u{F700}", to: window)
    XCTAssertEqual(model.activePane, .filter(.assigned), "前提: 打鍵直後の ↑ でフィルターへ移る")

    model.query = "221"
    model.focusFilter(.assigned)
    flush(window)
    XCTAssertEqual(model.activePane, .filter(.assigned), "モデル自身の query 更新が跳ね返らない")

    send(49, " ", to: window)
    XCTAssertEqual(model.issueFilters, [.assigned], "Space でチップがオンになる")
    XCTAssertEqual(model.query, "221", "フィルター中の Space は検索欄に空白を入れない")
    XCTAssertEqual(model.activePane, .filter(.assigned))

    send(49, " ", repeating: true, to: window)
    XCTAssertEqual(model.issueFilters, [.assigned], "Space のリピートは再切替しない")

    click(NSPoint(x: content.bounds.midX, y: content.bounds.maxY - 24), in: window)
    XCTAssertEqual(model.activePane, .list, "検索欄クリックで一覧へ戻る")
    send(49, " ", to: window)
    XCTAssertEqual(model.query, "221 ", "一覧復帰後の Space は空白を打つ（同期入力の対）")
  }

  private func firstScrollView(in root: NSView) -> NSScrollView? {
    if let scroll = root as? NSScrollView { return scroll }
    for subview in root.subviews {
      if let found = firstScrollView(in: subview) { return found }
    }
    return nil
  }
}
