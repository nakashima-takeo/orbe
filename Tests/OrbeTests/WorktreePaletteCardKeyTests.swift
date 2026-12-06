import AppKit
import SwiftUI
import XCTest

@testable import Orbe

/// 本物の `WorktreePaletteCard` を実 `NSWindow` に載せ、実 `NSEvent` のキーを入力欄へ届ける。キーの判断そのものは
/// `WorktreePaletteFieldKeyTests` が値で確かめる。
/// ⇧⇥ は AppKit では backtab の文字で届き、SwiftUI の `.tab` 判定だけでは拾えない形がある——拾えないと
/// ⇧⇥ が起動先を回したり、焦点が入力欄から外へ逃げて ↑↓ と打鍵が効かなくなる。ベースを選ぶ画面は
/// 入力欄を一覧と使い回すので、行き先の切り替えを誤ると、絞り込みが一覧の入力を書き換える・戻った後に
/// キーが効かない・↵ が別の候補に決まる、のどれかになる。別の画面で押し続けた ↵ のリピートが届くと、人が行を選ぶ前に
/// 起動する。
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

  /// 「ほか…」で ↵ するとベースを選ぶ画面になり、同じ入力欄が絞り込みを受ける（一覧の入力は残る）。
  /// ↵ で決めると一覧へ戻り、選んだ名前がベースになって、入力欄はそのまま ⇧⇥ を受ける。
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

  /// ベースを選ぶ画面の ↵ は、↑↓ で動かしたカーソルの候補に決める。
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

  /// 押し始めを見ていない ↵ のリピートだけが入力欄に届いても確定しない（タスク画面の ⌘↵ の押し始めでこの画面に替わり、
  /// 残りのリピートが入力欄の確定へ届く経路）。押し直した ↵ では確定する。
  func testEnterKeyRepeatAloneInTheFieldDecidesNothing() {
    let model = DesignSceneFixtures.worktreePaletteBasePickerModel()
    let window = mount(model)
    type("origin", into: window)

    send(36, "\r", repeating: true, to: window)
    XCTAssertEqual(model.mode, .basePicker, "リピートでは決めない")

    send(36, "\r", to: window)
    XCTAssertEqual(model.mode, .list, "押し直した ↵ で決める")
  }

  /// 掃除へ移ると、キーは検索欄でなく掃除の一覧が受ける（space は行のチェックを切り替え、文字は見えない検索欄に
  /// 入らない）。掃除から出ると、打った文字は再び検索欄に入る。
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

  /// 掃除を出ると、検索欄の文字は全選択されずキャレットが末尾に戻り、次の打鍵は打ってあった文字の後ろに足される
  /// （掃除へ寄った後も同じ絞り込みを続けられる）。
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

  /// 別の画面で押し始めた ↵ を押し続け、この画面に差し替わった後のリピートだけが入力欄に届いても、人が行を選ぶ前に
  /// 実行しない。押した瞬間の ↵ は実行する。
  func testEnterKeyRepeatFromAnotherScreenDoesNotExecute() {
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

  /// 一覧の空き余白クリックでフィルター・左レールから `.list` へ戻る（1 行時・0 行時とも）。
  /// 行内「ブラウザで開く」クリックは URL を開くだけで選択もペインも動かさない。
  func testClickingEmptyListAreaReturnsToListWithoutBreakingOpenInBrowser() throws {
    let model = DesignSceneFixtures.worktreePaletteIssuesModel()
    var opened: [URL] = []
    model.onOpenURL = { opened.append($0) }
    let window = mount(model)
    placeOffscreen(window)
    XCTAssertGreaterThan(model.items.count, 1, "前提: 複数行がある状態で非選択行のボタンを試す")

    let content = try XCTUnwrap(window.contentView)
    let diag = EmptyListClickDiagnostics(model: model, window: window, content: content)
    addTeardownBlock { MainActor.assumeIsolated { diag.stop() } }

    model.move(1)
    XCTAssertEqual(model.selected, 1, "前提: 2 行目を選択中")
    model.focusFilter(.assigned)
    flush(window)
    let initialScroll = try XCTUnwrap(firstScrollView(in: content))
    let initialFrame = initialScroll.convert(initialScroll.bounds, to: nil)
    // 1 行目（非選択行、上端 padding 6 + 行高 28 の中央）の右端（padding 6 + 行右 padding 10 + ボタン幅 19 の中央）。
    let openButtonPoint = NSPoint(x: initialFrame.maxX - 25, y: initialFrame.maxY - 20)
    diag.recordClick("#1(open)", at: openButtonPoint) { click(openButtonPoint, in: window) }
    XCTAssertEqual(
      opened.map(\.lastPathComponent), ["221"], "クリックした 1 行目の URL を開く\n\(diag.summary())")
    XCTAssertEqual(
      model.activePane, .filter(.assigned), "ブラウザで開くはペインを動かさない\n\(diag.summary())")
    XCTAssertEqual(model.selected, 1, "非選択行のブラウザで開くは選択を動かさない\n\(diag.summary())")

    type("221", into: window)
    XCTAssertEqual(model.items.count, 1, "前提: 1 行に絞られている")
    let scrollView = try XCTUnwrap(firstScrollView(in: content))
    let frame = scrollView.convert(scrollView.bounds, to: nil)
    diag.recordNote("after type(221) before focusFilter", frame: frame)

    model.focusFilter(.assigned)
    flush(window)
    let frameAfterFilter = scrollView.convert(scrollView.bounds, to: nil)
    diag.recordNote("after focusFilter+flush", frame: frameAfterFilter)
    let emptyCenter = NSPoint(x: frame.midX, y: frame.minY + 12)
    diag.recordClick("#2(empty-filter)", at: emptyCenter) { click(emptyCenter, in: window) }
    diag.assertReturnedToList(
      "#2(empty-filter)", extraFlush: { flush(window) },
      "1 行時の下側余白クリックでフィルターから一覧へ戻る")

    model.focusRail()
    flush(window)
    // 直前クリックと doubleClickInterval 内に同一座標で clickCount: 1 を連打すると実機のイベント列と食い違うため、
    // 同じ下側余白内の別の点をクリックする。
    let emptyRight = NSPoint(x: frame.midX + 40, y: frame.minY + 12)
    diag.recordClick("#3(empty-rail)", at: emptyRight) { click(emptyRight, in: window) }
    diag.assertReturnedToList(
      "#3(empty-rail)", extraFlush: { flush(window) },
      "1 行時の下側余白クリックで左レールから一覧へ戻る")

    model.query = "worktree"
    model.onQueryChanged()
    model.toggleFilter(.assigned)
    XCTAssertTrue(model.items.isEmpty, "前提: 絞り込みで 0 件")
    model.focusFilter(.assigned)
    flush(window)
    let emptyLeft = NSPoint(x: frame.midX - 40, y: frame.minY + 12)
    diag.recordClick("#4(empty-zero)", at: emptyLeft) { click(emptyLeft, in: window) }
    diag.assertReturnedToList(
      "#4(empty-zero)", extraFlush: { flush(window) },
      "0 行時の下側余白クリックでフィルターから一覧へ戻る")
  }

  /// フィルター・左レール上の無修飾 `↵` は検索語を全選択せずキャレット位置を保ち、直後の打鍵が末尾に追記される。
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

  /// モデル自身の `query` 書き換えは描画更新で `onQueryChanged` へ跳ね返らずフィルターを維持し、フィルター中の
  /// `Space` は検索欄へ空白を入れずにチップを切り替える（リピート無視）。検索欄（overlay）のクリックで一覧へ戻り、
  /// 以降の `Space` は検索欄へ空白を打つ。
  ///
  /// モデル自身の `query` 書き換えが跳ね返ってよい場合は無いため、その 1 点には対のテストを置けない。跳ね返るなら
  /// `flush` の 1 回の更新で `.list` へ落ちる前提（`WorktreePaletteCard` に `.onChange(of: model.query)` を戻すと
  /// 落ちることを確認済み。query 変更の届け方を変えたときは確かめ直す）。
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

/// macOS 26 CI で断続失敗する空き余白クリックテストの一時診断記録。失敗時メッセージにのみ展開する。
@MainActor
private final class EmptyListClickDiagnostics {
  private let model: WorktreePaletteModel
  private let window: NSWindow
  private let content: NSView
  private var monitor: Any?
  private var lines: [String] = []
  private var totalEvents = 0
  private var recentEvents: [String] = []
  private var recentResponders: [String] = []

  init(model: WorktreePaletteModel, window: NSWindow, content: NSView) {
    (self.model, self.window, self.content) = (model, window, content)
    let handler: (NSEvent) -> NSEvent? = { [weak self] event in
      MainActor.assumeIsolated { self?.record(event) }
      return event
    }
    monitor = NSEvent.addLocalMonitorForEvents(
      matching: [.leftMouseDown, .leftMouseUp], handler: handler)
    (window as? OrbeWindow)?.onFirstResponderChange = { [weak self] in
      self?.recentResponders.append(Self.typeName($0))
    }
  }
  func stop() {
    if let monitor { NSEvent.removeMonitor(monitor) }
    monitor = nil
    (window as? OrbeWindow)?.onFirstResponderChange = nil
  }
  func recordNote(_ label: String, frame: NSRect) {
    lines.append("[\(label)] frame=\(Self.rect(frame)) \(snapshot(point: nil))")
  }
  func recordClick(_ label: String, at point: NSPoint, perform: () -> Void) {
    if !recentEvents.isEmpty { lines.append("[\(label) strayEvents] \(recentEvents)") }
    (recentEvents, recentResponders) = ([], [])
    lines.append("[\(label) before] pt=\(Self.point(point)) \(snapshot(point: point))")
    perform()
    let pending = NSApp.nextEvent(
      matching: .leftMouseUp, until: .distantPast, inMode: .default, dequeue: false
    ).map(formatEvent)
    lines.append("[\(label) after] pt=\(Self.point(point)) \(snapshot(point: point))")
    lines.append(
      "[\(label) ev(\(recentEvents.count))] \(recentEvents)"
        + " frSeq=\(recentResponders) pendingUp=\(pending ?? "nil")")
    (recentEvents, recentResponders) = ([], [])
  }
  func assertReturnedToList(
    _ label: String, extraFlush: () -> Void, _ reason: String,
    file: StaticString = #filePath, line: UInt = #line
  ) {
    let pane = model.activePane
    guard pane != .list else { return }
    let tok = model.focusToken
    (recentEvents, recentResponders) = ([], [])
    extraFlush()
    lines.append(
      "[\(label) extraFlush] pane=\(pane)->\(model.activePane)"
        + " tok=\(tok)->\(model.focusToken) fr=\(Self.typeName(window.firstResponder))"
        + " ev=\(recentEvents) frSeq=\(recentResponders)")
    XCTAssertEqual(pane, .list, "\(reason)\n\(summary())", file: file, line: line)
  }
  func summary() -> String {
    let os = ProcessInfo.processInfo.operatingSystemVersionString
    let dbl = String(format: "%.3f", NSEvent.doubleClickInterval)
    return (["--- click diag (os=\(os), dbl=\(dbl)s, totalEv=\(totalEvents)) ---"] + lines)
      .joined(separator: "\n")
  }
  private func record(_ event: NSEvent) {
    totalEvents += 1
    recentEvents.append(formatEvent(event))
  }
  private func formatEvent(_ e: NSEvent) -> String {
    let kind = e.type == .leftMouseDown ? "down" : "up"
    let hitAFM = content.hitTest(e.locationInWindow)?.acceptsFirstMouse(for: e)
    let ts = String(format: "%.6f", e.timestamp)
    return "\(kind)(loc=\(Self.point(e.locationInWindow)),win=\(e.windowNumber),"
      + "clicks=\(e.clickCount),num=\(e.eventNumber),ts=\(ts),"
      + "fr=\(Self.typeName(window.firstResponder)),pane=\(model.activePane),"
      + "tok=\(model.focusToken),afmHit=\(hitAFM.map(String.init) ?? "nil"),"
      + "afmRoot=\(content.acceptsFirstMouse(for: e)))"
  }
  private func snapshot(point: NSPoint?) -> String {
    let scrolls = Self.allScrollViews(in: content).map { s in
      let addr = Unmanaged.passUnretained(s).toOpaque()
      let doc = s.documentView.map { Self.rect($0.frame) } ?? "nil"
      return "\(addr):\(Self.rect(s.convert(s.bounds, to: nil)))/doc=\(doc)"
    }
    let card = content.subviews.first.map { Self.rect($0.convert($0.bounds, to: nil)) } ?? "nil"
    let hit = point.map { p in
      content.hitTest(p).map { "\(Self.typeName($0))@\(Self.rect($0.convert($0.bounds, to: nil)))" }
        ?? "nil"
    }
    return "winF=\(Self.rect(window.frame)) winNum=\(window.windowNumber)"
      + " vis=\(window.isVisible) key=\(window.isKeyWindow) cardF=\(card)"
      + " pane=\(model.activePane) tok=\(model.focusToken) sel=\(model.selected)"
      + " items=\(model.items.count) fr=\(Self.typeName(window.firstResponder))"
      + " scrolls(\(scrolls.count))=\(scrolls)\(hit.map { " hit=\($0)" } ?? "")"
  }
  private static func allScrollViews(in root: NSView) -> [NSScrollView] {
    ((root as? NSScrollView).map { [$0] } ?? []) + root.subviews.flatMap(allScrollViews)
  }
  private static func typeName(_ o: AnyObject?) -> String {
    o.map { String(describing: Swift.type(of: $0)) } ?? "nil"
  }
  private static func point(_ p: NSPoint) -> String { String(format: "(%.1f,%.1f)", p.x, p.y) }
  private static func rect(_ r: NSRect) -> String {
    String(format: "(%.1f,%.1f,%.1f,%.1f)", r.origin.x, r.origin.y, r.size.width, r.size.height)
  }
}
