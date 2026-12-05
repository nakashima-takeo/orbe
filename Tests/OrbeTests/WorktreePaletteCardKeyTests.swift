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
}
