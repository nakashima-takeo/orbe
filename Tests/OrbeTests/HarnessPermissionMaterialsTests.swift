import OrbeTestSupport
import XCTest

@testable import Orbe

final class HarnessPermissionMaterialsTests: OrbeTestCase {
  func testItemsAreSanitizedAndCappedByCount() {
    let empty = HarnessPermissionMaterials()
    XCTAssertTrue(empty.items.isEmpty)
    XCTAssertEqual(empty.omittedCount, 0)
    XCTAssertNil(empty.arguments)

    let maxItems = HarnessPermissionMaterials.maxItems
    let capped = HarnessPermissionMaterials(
      content: [.text(" \n ")] + (0..<maxItems + 2).map { .text("item-\($0)") })
    XCTAssertEqual(capped.items.count, maxItems)
    XCTAssertEqual(capped.items.first, .text(.init(text: "item-0", isTruncated: false)))
    XCTAssertEqual(capped.omittedCount, 2, "空の文は数えず、載せなかった材料の数だけを返す")

    let clean = HarnessPermissionMaterials(content: [
      .text("l1\r\nl2\rl3\t\u{202E}\u{E0041}\u{0007}\u{200B}\u{00A0}ok")
    ])
    XCTAssertEqual(
      clean.items,
      [
        .text(
          .init(
            text: "l1\nl2\\u{000D}l3\t\\u{202E}\\u{E0041}\\u{0007}\\u{200B}\\u{00A0}ok",
            isTruncated: false))
      ])
  }

  func testCommandComesBeforeOtherMaterials() {
    XCTAssertEqual(
      HarnessPermissionMaterials(
        command: "swift test\n--filter A", content: [.text("テストを実行する")]
      ).items,
      [
        .command(.init(text: "swift test\n--filter A", isTruncated: false)),
        .text(.init(text: "テストを実行する", isTruncated: false)),
      ])
  }

  func testExecutedCommandIsReadFromTheArgumentOfEachCLI() {
    func command(
      _ cli: HarnessAgentKind, kind: String = "execute", _ rawInput: [String: HarnessJSONValue]
    ) -> String? {
      cli.executedCommand(
        of: HarnessACPToolCallInfo(
          toolCallId: "t", title: nil, name: nil, kind: kind, status: nil, content: nil,
          rawInput: .object(rawInput), meta: nil))
    }
    let bash: [String: HarnessJSONValue] = ["command": .string("ls")]
    let runCommand: [String: HarnessJSONValue] = [
      "CommandLine": .string("ls"), "Cwd": .string("/"),
    ]
    XCTAssertEqual(command(.claude, bash), "ls")
    XCTAssertEqual(command(.codex, kind: "Execute", bash), "ls")
    XCTAssertEqual(command(.agy, runCommand), "ls")
    XCTAssertNil(
      command(.claude, kind: "edit", bash), "種類が execute でなければ、引数の command をコマンドとみなさない")
    XCTAssertNil(command(.claude, ["command": .array([.string("ls")])]))
  }

  func testDiffRowsAreActualChangesWithinRowCap() {
    let shared = (0..<200).map { "same-\($0)" }
    let oldLines = shared + (0..<300).map { "old-\($0)" }
    let newLines = shared + (0..<300).map { "new-\($0)" }
    let old = oldLines.joined(separator: "\n") + "\n"
    let new = newLines.joined(separator: "\n") + "\n"
    let many = HarnessPermissionMaterials(content: [
      .diff(path: "a\u{202E}\nb.swift", oldText: old, newText: new), .text("tail"),
    ])
    XCTAssertEqual(many.items.last, .text(.init(text: "tail", isTruncated: false)))
    let rows = many.firstDiff
    XCTAssertEqual(rows?.path, "a\\u{202E}\\u{000A}b.swift")
    XCTAssertEqual(rows?.isTruncated, true)
    assertRowsAreActualChanges(rows?.result, old: oldLines, new: newLines)
    XCTAssertEqual(rows?.result.addedCount, 300)
    XCTAssertEqual(rows?.result.removedCount, 300)
    XCTAssertEqual(rows?.result.rows.count, HarnessDiffBuilder.defaultMaxDisplayRows)
    XCTAssertEqual(rows?.result.truncatedRowCount, 2 + 600 - 400)
  }

  func testDiffRowsAreActualChangesWithinByteCap() {
    let wideOld = (0..<100).map { "old-\($0)-" + String(repeating: "あ", count: 500) }
    let wideNew = (0..<100).map { "new-\($0)-" + String(repeating: "あ", count: 500) }
    let wide = HarnessPermissionMaterials(content: [
      .diff(
        path: "wide.swift", oldText: wideOld.joined(separator: "\n"),
        newText: wideNew.joined(separator: "\n")),
      .diff(path: "next.swift", oldText: nil, newText: String(repeating: "x", count: 2_000)),
    ])
    let wideDiff = wide.firstDiff
    let usedBytes = wideDiff?.result.rows.reduce(0) { $0 + ($1.lineText?.utf8.count ?? 0) }
    XCTAssertLessThanOrEqual(usedBytes ?? .max, HarnessPermissionMaterials.maxBytes)
    XCTAssertGreaterThan(usedBytes ?? 0, HarnessPermissionMaterials.maxBytes - 2_000)
    XCTAssertEqual(wideDiff?.result.addedCount, 100)
    XCTAssertEqual(wideDiff?.result.removedCount, 100)
    assertRowsAreActualChanges(wideDiff?.result, old: wideOld, new: wideNew)
    guard case .diff(let next)? = wide.items.last else { return XCTFail("後ろの差分が無い") }
    XCTAssertEqual(next.path, "next.swift")
    XCTAssertTrue(next.isTruncated)
    XCTAssertEqual(next.result.rows, [], "上限を使い切った後の差分は、行を省いてパスと行数を残す")
    XCTAssertEqual(next.result.addedCount, 1)
  }

  func testDiffTooLargeToCalculateKeepsOnlyPath() {
    let tooLarge = HarnessPermissionMaterials(content: [
      .diff(path: "huge.txt", oldText: "a", newText: String(repeating: "b\n", count: 30_000))
    ])
    XCTAssertEqual(tooLarge.firstDiff?.result, .inputTooLarge)
    XCTAssertEqual(tooLarge.firstDiff?.isTruncated, true)

    func changing(_ count: Int) -> HarnessDiffResult? {
      func text(_ name: String) -> String {
        (0..<count).map { "\(name)-\($0)\nsame-\($0)\n" }.joined()
      }
      return HarnessPermissionMaterials(content: [
        .diff(path: "a.txt", oldText: text("old"), newText: text("new"))
      ]).firstDiff?.result
    }
    let atLimit = HarnessDiffMetrics.editLimit / 2
    XCTAssertEqual(changing(atLimit)?.addedCount, atLimit)
    XCTAssertEqual(changing(atLimit)?.removedCount, atLimit)
    XCTAssertEqual(
      changing(atLimit + 1), .inputTooLarge, "変わっていない行を、変更として見せない")
  }

  func testDiffOnlyAddingOrOnlyRemovingIsCalculatedBeyondEditLimit() {
    let count = HarnessDiffMetrics.editLimit + 1
    let short = "first\nlast\n"
    let long = "first\n" + (0..<count).map { "line-\($0)\n" }.joined() + "last\n"
    let materials = HarnessPermissionMaterials(content: [
      .diff(path: "added.txt", oldText: short, newText: long),
      .diff(path: "removed.txt", oldText: long, newText: short),
    ])
    let results = materials.items.map { item -> HarnessDiffResult? in
      if case .diff(let diff) = item { diff.result } else { nil }
    }
    XCTAssertEqual(results.map { $0?.addedCount }, [count, 0])
    XCTAssertEqual(results.map { $0?.removedCount }, [0, count])
    XCTAssertEqual(results[0]?.rows.first, .context(lineNumber: 1, text: "first"))
    XCTAssertEqual(results[1]?.rows.dropFirst().first, .removed(lineNumber: 2, text: "line-0"))
  }

  private func assertRowsAreActualChanges(
    _ result: HarnessDiffResult?, old: [String], new: [String],
    file: StaticString = #filePath, line: UInt = #line
  ) {
    for row in result?.rows ?? [] {
      switch row {
      case .added(let number, let text):
        XCTAssertEqual(text, new[number - 1], file: file, line: line)
        XCTAssertFalse(old.contains(text), file: file, line: line)
      case .removed(let number, let text):
        XCTAssertEqual(text, old[number - 1], file: file, line: line)
        XCTAssertFalse(new.contains(text), file: file, line: line)
      case .context(let number, let text):
        XCTAssertEqual(text, new[number - 1], file: file, line: line)
      case .hunkSeparator:
        break
      }
    }
  }

  func testTextAndPathMarkTruncation() {
    let maxBytes = HarnessPermissionMaterials.maxBytes
    let multibyte = String(repeating: "あ", count: maxBytes / 3 + 1)
    let textCut = HarnessPermissionMaterials(content: [.text(multibyte), .text("xy")])
    XCTAssertEqual(
      textCut.items,
      [
        .text(.init(text: String(repeating: "あ", count: maxBytes / 3), isTruncated: true)),
        .text(.init(text: "x", isTruncated: true)),
      ])

    let maxPath = HarnessTextSanitizer.maxToolTitleLimit
    func diff(path: String) -> HarnessPermissionDiff? {
      HarnessPermissionMaterials(content: [.diff(path: path, oldText: "o", newText: "n")]).firstDiff
    }
    let longPath = diff(path: String(repeating: "p", count: maxPath + 1))
    XCTAssertEqual(longPath?.path, String(repeating: "p", count: maxPath - 1) + "…")
    XCTAssertEqual(longPath?.isTruncated, true)
    XCTAssertEqual(longPath?.result.rows.count, 2)
    let noisyPath = diff(path: String(repeating: " ", count: maxPath * 8) + "a.swift")
    XCTAssertEqual(
      noisyPath?.path, String(repeating: "\\u{0020}", count: (maxPath - 1) / 8) + "…")
    XCTAssertEqual(noisyPath?.isTruncated, true)
    let exactPath = String(repeating: "p", count: maxPath)
    XCTAssertEqual(diff(path: exactPath)?.isTruncated, false)
    XCTAssertEqual(diff(path: exactPath + "   ")?.isTruncated, true, "末尾の空白も可視化の対象")
    XCTAssertEqual(diff(path: exactPath + "\u{202E}")?.isTruncated, true)
    XCTAssertFalse(
      HarnessTextSanitizer.sanitizeApprovalSingleLineResult(exactPath + "   ", limit: maxPath)
        .truncated,
      "対照: UI ラベル系では末尾 ASCII 空白のみは切り詰め扱いにしない")
  }

  func testArgumentsAreFormattedAndCapped() {
    let formatted = HarnessPermissionMaterials(
      rawInput: .object([
        "z": .double(.nan),
        "empty": .object([:]),
        "arr": .array([
          .null, .bool(true), .bool(false), .int(-42), .double(1.5), .array([]), .object([:]),
        ]),
        "a": .string(
          "hi\"\\\r\t\u{0008}\u{000C}\u{202E}\u{0007}\u{2028}\u{E0041}\u{200B}\u{FFF9}\u{00A0}\n"),
      ]))
    XCTAssertEqual(formatted.arguments?.isTruncated, false)
    XCTAssertEqual(
      formatted.arguments?.text,
      """
      {
        "a": "hi\\"\\\\\\r\\t\\b\\f\\u202E\\u0007\\u2028\\uDB40\\uDC41\\u200B\\uFFF9\\u00A0\\n",
        "arr": [
          null,
          true,
          false,
          -42,
          1.5,
          [],
          {}
        ],
        "empty": {},
        "z": null
      }
      """)

    let huge = HarnessPermissionMaterials(
      rawInput: .object(["k": .string(String(repeating: "あ", count: 10_000))]))
    XCTAssertEqual(huge.arguments?.isTruncated, true)
    XCTAssertLessThanOrEqual(
      huge.arguments?.text.utf8.count ?? Int.max, HarnessPermissionMaterials.maxArgumentsBytes)
  }
}
