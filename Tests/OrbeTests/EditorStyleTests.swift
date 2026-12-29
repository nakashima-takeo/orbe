import AppKit
import OrbeEditorCore
import XCTest

@testable import Orbe

@MainActor
final class EditorStyleTests: OrbeTestCase {
  private func resolved(_ color: NSColor, _ appearance: NSAppearance.Name) -> NSColor? {
    var result: NSColor?
    NSAppearance(named: appearance)?.performAsCurrentDrawingAppearance {
      result = color.usingColorSpace(.sRGB)
    }
    return result
  }

  func testMarkAndDecorationColorsCarryTheSampleAlphasAndFollowTheAppearance() throws {
    let style = EditorStyle.make()
    let marks = [
      (style.marks.added, Theme.Color.diffAdded), (style.marks.modified, Theme.Color.diffModified),
      (style.marks.removed, Theme.Color.diffRemoved),
    ]
    for (mark, token) in marks {
      for appearance in [NSAppearance.Name.darkAqua, .aqua] {
        let resolved = try XCTUnwrap(self.resolved(mark, appearance))
        let base = try XCTUnwrap(self.resolved(token, appearance))
        XCTAssertEqual(resolved.alphaComponent, 0.85, accuracy: 0.01)
        XCTAssertEqual(resolved.redComponent, base.redComponent, accuracy: 0.002)
        XCTAssertEqual(resolved.greenComponent, base.greenComponent, accuracy: 0.002)
        XCTAssertEqual(resolved.blueComponent, base.blueComponent, accuracy: 0.002)
      }
      XCTAssertNotEqual(
        try XCTUnwrap(resolved(mark, .darkAqua)), try XCTUnwrap(resolved(mark, .aqua)))
    }
    XCTAssertEqual(
      try XCTUnwrap(resolved(style.decorations.whitespaceColor, .darkAqua)).alphaComponent, 0.55,
      accuracy: 0.01)
  }

  func testGitColorsAreDistinctFromEachOther() throws {
    let git = [Theme.Color.diffAdded, Theme.Color.diffModified, Theme.Color.diffRemoved]
    for appearance in [NSAppearance.Name.darkAqua, .aqua] {
      let gitValues = try git.map { "\(try XCTUnwrap(resolved($0, appearance)))" }
      XCTAssertEqual(Set(gitValues).count, git.count, "\(appearance) で追加・変更・削除が同じ色")
    }
  }

  func testEveryRoleHasADistinctColorThatFollowsTheAppearance() throws {
    let style = EditorStyle.make()
    var darkValues: Set<String> = []
    for role in SyntaxRole.allCases {
      let color = try XCTUnwrap(style.roleColors[role], "\(role) に色が無い（素の文字色で描かれる）")
      let dark = try XCTUnwrap(resolved(color, .darkAqua))
      let light = try XCTUnwrap(resolved(color, .aqua))
      XCTAssertNotEqual(dark, light, "\(role) の色が外観で解き直されない")
      darkValues.insert("\(dark)")
    }
    XCTAssertEqual(darkValues.count, SyntaxRole.allCases.count, "役割ごとに違う色（取り違えの検知）")
  }

  func testTextCaretAndLineNumberColorsFollowTheAppearance() throws {
    let style = EditorStyle.make()
    for color in [style.textColor, style.caretColor, style.gutterTextColor] {
      XCTAssertNotEqual(
        try XCTUnwrap(resolved(color, .darkAqua)), try XCTUnwrap(resolved(color, .aqua)))
    }
    XCTAssertEqual(
      try XCTUnwrap(resolved(style.gutterTextColor, .darkAqua)).alphaComponent, 0.55, accuracy: 0.01
    )
    XCTAssertEqual(try XCTUnwrap(resolved(style.textColor, .darkAqua)).alphaComponent, 1)
  }

  func testOmittedLabelAbbreviatesAtTheUnitBoundaries() {
    let en = EditorStyle.OmittedLabel(language: .en, locale: Locale(identifier: "en_US"))
    let ja = EditorStyle.OmittedLabel(language: .ja, locale: Locale(identifier: "ja_JP"))
    XCTAssertEqual(en(999), "999 more")
    XCTAssertEqual(en(999_949), "999.9K more")
    XCTAssertEqual(en(999_950), "1M more")
    XCTAssertEqual(en(999_999), "1M more")
    XCTAssertEqual(en(1_000_000), "1M more")
    XCTAssertEqual(ja(9_999), "ほか 9,999字")
    XCTAssertEqual(ja(10_000), "ほか 1万字")
    XCTAssertEqual(ja(12_345), "ほか 1.2万字")
    XCTAssertEqual(ja(99_999_999), "ほか 1億字")
  }

  func testOmittedLabelWritesNumbersAsTheRegionsNumberFormat() {
    func reference(_ count: Int, _ language: Language, _ locale: Locale) -> String {
      let ladder: [(unit: Double, suffix: String)] =
        language == .ja
        ? [(10_000, "万"), (100_000_000, "億")] : [(1_000, "K"), (1_000_000, "M"), (1e9, "B")]
      var value = count.formatted(.number.grouping(.automatic).locale(locale))
      var index = ladder.lastIndex { Double(count) >= $0.unit }
      while let i = index {
        let rounded = (Double(count) / ladder[i].unit * 10).rounded() / 10
        if i + 1 < ladder.count, rounded * ladder[i].unit >= ladder[i + 1].unit {
          index = i + 1
          continue
        }
        value =
          rounded.formatted(.number.precision(.fractionLength(0...1)).locale(locale))
          + ladder[i].suffix
        index = nil
      }
      return L10n.format(.editorOmittedCharacters, language, value)
    }
    let counts = [
      0, 1, 9, 10, 999, 1_000, 1_234, 9_999, 10_000, 12_345, 99_999, 100_000, 123_456, 999_949,
      999_950, 1_000_000, 1_234_567, 99_999_999, 100_000_000, 123_456_789, 1_000_000_000,
      12_345_678_901,
    ]
    for identifier in [
      "en_US", "ja_JP", "de_DE", "fr_FR", "es_ES", "ar_EG", "ja_JP@numbers=jpan", "en_US_POSIX",
    ] {
      let locale = Locale(identifier: identifier)
      for language in Language.allCases {
        let label = EditorStyle.OmittedLabel(language: language, locale: locale)
        for count in counts {
          XCTAssertEqual(
            label(count), reference(count, language, locale), "\(identifier) \(language) \(count)")
        }
      }
    }
  }
}
