import XCTest

@testable import Orbe

final class HelpCatalogTests: OrbeTestCase {
  private var keyboardIDs: Set<String> {
    Set(HelpCatalog.keyboard.flatMap { $0.map(\.id) })
  }

  func testCombosResolveToKeyboardKeys() {
    let ids = keyboardIDs
    for group in HelpCatalog.all {
      for row in group.rows {
        for id in row.combo {
          XCTAssertTrue(ids.contains(id), "\(row.key) の combo id \(id) が KB 配列に無い")
        }
        XCTAssertFalse(row.combo.isEmpty, "\(row.key) の combo が空")
      }
    }
  }

  func testTopPicksAreSubsetOfCategoryRows() {
    for (title, keys) in HelpCatalog.topPicks {
      guard let group = HelpCatalog.all.first(where: { $0.title == title }) else {
        XCTFail("厳選カテゴリ \(title) が all に無い")
        continue
      }
      let rowKeys = Set(group.rows.map(\.key))
      for key in keys {
        XCTAssertTrue(rowKeys.contains(key), "厳選 \(key) がカテゴリ \(title) の行に無い")
      }
    }
    let derived = HelpCatalog.topGroups.reduce(0) { $0 + $1.rows.count }
    let picked = HelpCatalog.topPicks.values.reduce(0) { $0 + $1.count }
    XCTAssertEqual(derived, picked, "topGroups の行数が厳選数と一致しない")
  }

  func testTabTraversalPrefersArrowsOverBrackets() {
    let picks = HelpCatalog.topPicks[.helpCatWorkspaceTabs] ?? []
    XCTAssertTrue(picks.contains("⌘⇧→"), "トップ厳選のタブ移動が矢印 ⌘⇧→ でない")
    XCTAssertFalse(picks.contains("⌘⇧]"), "トップ厳選に括弧 ⌘⇧] が載っている")

    guard let group = HelpCatalog.all.first(where: { $0.title == .helpCatWorkspaceTabs })
    else {
      return XCTFail("カテゴリ helpCatWorkspaceTabs が all に無い")
    }
    let traversal = ["⌘⇧→", "⌘⇧←", "⌘⇧]", "⌘⇧["]
    XCTAssertEqual(
      group.rows.map(\.key).filter(traversal.contains), traversal,
      "一覧のタブ移動 4 行が 矢印 → 括弧 の順に並んでいない")
  }

  func testDisplayKeysAreUnique() {
    let keys = HelpCatalog.all.flatMap { $0.rows.map(\.key) }
    XCTAssertEqual(keys.count, Set(keys).count, "表示キーが重複している")
  }

  func testKeyboardIDsAreUnique() {
    let ids = HelpCatalog.keyboard.flatMap { $0.map(\.id) }
    XCTAssertEqual(ids.count, Set(ids).count, "KB 配列の id が重複している")
  }

  func testAttentionGestureIsListedAndTopPicked() {
    guard let agents = HelpCatalog.all.first(where: { $0.title == .helpCatAgents }) else {
      return XCTFail("カテゴリ helpCatAgents が all に無い")
    }
    guard let row = agents.rows.first(where: { $0.key == "⌘⌘" }) else {
      return XCTFail("⌘⌘ の行が エージェント カテゴリに無い")
    }
    XCTAssertEqual(row.combo, ["cmd"], "⌘⌘ の点灯は ⌘ キーそのもの")
    XCTAssertTrue(
      HelpCatalog.topPicks[.helpCatAgents]?.contains("⌘⌘") == true,
      "発見不能な ⌘⌘ がトップ厳選に載っていない")
  }

  func testOnlyTheTwoGesturesAreModifierOnly() {
    let modifierOnly = HelpCatalog.all.flatMap(\.rows)
      .filter { Set($0.combo).isSubset(of: HelpCatalog.modifierKeys) }
      .map(\.key)
    XCTAssertEqual(modifierOnly, ["⌥", "⌘⌘"])
  }

  func testDisplayedKeyMatchesCombo() {
    let ids: [Character: String] = [
      "⌘": "cmd", "⇧": "shift", "⌥": "opt", "⌃": "ctrl", "↑": "ud", "↓": "ud", "←": "left",
      "→": "right", "⇥": "tab", "↵": "return", "+": "=",
    ]
    for row in HelpCatalog.all.flatMap(\.rows) {
      let shown = row.key.split(separator: " ").flatMap { key in
        key == "esc" ? ["esc"] : key.map { ids[$0] ?? $0.lowercased() }
      }
      XCTAssertEqual(
        Set(shown), Set(row.combo),
        "\(row.key) の表示と combo が食い違う")
    }
  }
}
