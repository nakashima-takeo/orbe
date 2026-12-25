import AppKit
import OrbeEditorCore
import XCTest

@testable import OrbeEditorEngine

extension FramePerfTests {
  func testJapaneseCommentedCode() throws {
    _ = try measure(
      label: "japanese-comments",
      text: Self.copies(of: "Sources/OrbeEditorCore/Surface/ZoneTextLayout.swift", bytes: 200_000))
  }

  func testSymbolsAfterJapanese() throws {
    _ = try measure(
      label: "symbols-after-japanese", text: Self.symbolsAfterJapanese(bytes: 200_000))
  }

  func testLongJapaneseMarkdownOverTheLimit() throws {
    let text = try Self.copies(of: "docs/design/design-system.md", bytes: Self.wrapLimit + 100_000)
    _ = try measure(
      label: "long-japanese-markdown over the limit", text: text,
      frameLimit: HeadlessDriver.period * 1000, gatesLateCommits: false)
  }

  func testLongJapaneseMarkdownWrapped() throws {
    _ = try measure(
      label: "long-japanese-markdown wrapped",
      text: Self.copies(of: "docs/design/design-system.md", bytes: 200_000))
  }

  func testTypingAfterJapaneseSymbols() throws {
    let opened = try attach(Self.symbolsAfterJapanese(bytes: 200_000))
    _ = gateStrokes(
      opened, scenario: "typing", label: "symbols-after-japanese", stroke: Self.type)
  }

  static func copies(of path: String, bytes: Int) throws -> String {
    let root = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let lines = try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
      .components(separatedBy: "\n")
    var text = ""
    var copy = 0
    while text.utf8.count < bytes {
      copy += 1
      for line in lines { text += line.isEmpty ? "\n" : "\(line) \(copy)\n" }
    }
    return text
  }

  static func symbolsAfterJapanese(bytes: Int) -> String {
    let phrases = [
      "注意※ 行の型の地は行の全部の段に出る。", "設定★を変えると、", "状態◐の印が替わる（切替⇄）。",
      "`RowLayout` の行の高さは段の数で決まる。", "結論⇒ 折り返しの幅は区画の幅から半角 1 字を引く。",
      "温度は 23℃ のまま、", "記号◆の後ろの字も和文の字体で出る。", "日本語の文の途中の※と★。",
    ]
    var text = ""
    var row = 0
    while text.utf8.count < bytes {
      var line = "- \(row) "
      var k = row
      while line.count < 60 + row % 5 * 10 {
        line += phrases[k % phrases.count]
        k = (k * 31 + 7) % 1_000_003
      }
      text += line + "\n"
      row += 1
    }
    return text
  }
}
