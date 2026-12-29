import XCTest

@testable import Orbe

private struct TemplateCase {
  let label: String
  let ja: String
  let en: String
}

private struct InvalidSyntaxCase {
  let label: String
  let ja: String
  let en: String
  let expected: [L10nCompletenessTests.FormatValidationFailureKind]
}

final class L10nCompletenessTests: OrbeTestCase {
  func testEveryKeyHasNonEmptyJapaneseAndEnglish() {
    for key in L10nKey.allCases {
      guard let entry = L10n.table[key] else {
        XCTFail("L10n.table に \(key) が無い")
        continue
      }
      XCTAssertFalse(
        entry.ja.trimmingCharacters(in: .whitespaces).isEmpty, "\(key) の ja が空")
      XCTAssertFalse(
        entry.en.trimmingCharacters(in: .whitespaces).isEmpty, "\(key) の en が空")
    }
  }

  func testEveryKeyHasMatchingFormatSpecifiersAcrossLanguages() {
    let literalPercentKeys: Set<L10nKey> = [
      .settingsHarnessFallbackLimitOnly
    ]
    for key in L10nKey.allCases {
      guard L10n.table[key] != nil else {
        XCTFail("L10n.table に \(key) が無い")
        continue
      }
      let entries = Language.allCases.map { (language: $0, template: L10n.string(key, $0)) }
      if literalPercentKeys.contains(key) {
        for entry in entries {
          XCTAssertTrue(
            entry.template.contains("%") && !entry.template.contains("%%"),
            "\(key) (\(entry.language)) のリテラル % 除外指定を見直す必要がある: \(entry.template)")
        }
        continue
      }
      for failure in FormatSpecifierValidator.validate(entries) {
        XCTFail("\(key): \(failure)")
      }
    }
  }

  func testFormatSpecifierValidatorAcceptsValidCases() {
    let validCases: [TemplateCase] = [
      TemplateCase(label: "素文言", ja: "設定", en: "Settings"),
      TemplateCase(
        label: "位置指定の語順入替", ja: "%1$@ の %2$lld 行を破棄", en: "Discard %2$lld lines in %1$@"),
      TemplateCase(label: "位置指定の重複参照", ja: "%1$@ と %2$@ (%1$@)", en: "%2$@ and %1$@ (%1$@)"),
      TemplateCase(label: "エスケープ %%", ja: "%lld%% 到達", en: "At %lld%%"),
      TemplateCase(label: "動的幅 *", ja: "%*d", en: "%*d"),
      TemplateCase(label: "位置指定の動的幅", ja: "%2$*1$@", en: "%1$d %2$@"),
      TemplateCase(label: "同値な指定子", ja: "%d %lld %.1f", en: "%i %qd %05.2lf"),
      TemplateCase(
        label: "各種有効指定子",
        ja: "%u %x %e %ld %c %C %s %S %p",
        en: "%u %X %E %ld %c %C %s %S %p"),
    ]
    for c in validCases {
      let failures = FormatSpecifierValidator.validate([(.ja, c.ja), (.en, c.en)])
      XCTAssertTrue(failures.isEmpty, "\(c.label) を誤って拒否した: \(failures)")
    }
  }

  func testFormatSpecifierValidatorRejectsMismatchCases() {
    let cases: [TemplateCase] = [
      TemplateCase(label: "個数不足", ja: "%@を隠す", en: "Hide"),
      TemplateCase(label: "個数過剰", ja: "%@を隠す", en: "Hide %@ %@"),
      TemplateCase(label: "型不一致", ja: "%@ 件", en: "%lld items"),
      TemplateCase(label: "変換種別不一致 (%u vs %x)", ja: "%u", en: "%x"),
      TemplateCase(label: "変換種別不一致 (%f vs %e)", ja: "%f", en: "%e"),
      TemplateCase(label: "長さ修飾子不一致 (%d vs %lld)", ja: "%d", en: "%lld"),
      TemplateCase(label: "長さ修飾子不一致 (%ld vs %lld)", ja: "%ld", en: "%lld"),
      TemplateCase(label: "文字型不一致 (%c vs %C)", ja: "%c", en: "%C"),
      TemplateCase(label: "文字列型不一致 (%s vs %S)", ja: "%s", en: "%S"),
      TemplateCase(label: "位置指定の型入替", ja: "%1$@ の %2$lld 行", en: "%1$lld lines in %2$@"),
      TemplateCase(label: "動的幅の欠落", ja: "%*d", en: "%d"),
    ]
    for c in cases {
      let failures = FormatSpecifierValidator.validate([(.ja, c.ja), (.en, c.en)])
      XCTAssertEqual(
        failures.map(\.kind), [.languageMismatch], "\(c.label) の失敗種別が期待と異なる: \(failures)")
    }
  }

  func testFormatSpecifierValidatorRejectsPositionalAndEscapedPercentErrors() {
    let cases: [InvalidSyntaxCase] = [
      InvalidSyntaxCase(
        label: "位置指定の欠番", ja: "%1$@ %2$@", en: "%1$@ %3$@", expected: [.missingPosition]),
      InvalidSyntaxCase(
        label: "位置指定と非位置指定の混在",
        ja: "%1$@ %2$@", en: "%1$@ %@", expected: [.mixedPositionalAndNonPositional]),
      InvalidSyntaxCase(
        label: "位置指定 0$", ja: "%1$@", en: "%0$@", expected: [.invalidPosition]),
      InvalidSyntaxCase(
        label: "同一位置の型矛盾",
        ja: "%1$@ %2$lld", en: "%1$@ %1$lld %2$lld", expected: [.conflictingPositionType]),
      InvalidSyntaxCase(
        label: "未エスケープ %", ja: "%lld%% 到達", en: "At %lld%", expected: [.malformedPercent]),
      InvalidSyntaxCase(
        label: "素文言への %% 誤記 (両側)",
        ja: "100%%", en: "100%%",
        expected: [.escapedPercentWithoutSpecifier, .escapedPercentWithoutSpecifier]),
      InvalidSyntaxCase(
        label: "素文言への %% 誤記 (片側)",
        ja: "100%%", en: "100 percent", expected: [.escapedPercentWithoutSpecifier]),
      InvalidSyntaxCase(
        label: "素文言の %% と未エスケープ %",
        ja: "100%%", en: "100%",
        expected: [.escapedPercentWithoutSpecifier, .malformedPercent]),
    ]
    assertInvalidSyntaxCases(cases)
  }

  func testFormatSpecifierValidatorRejectsUnsupportedSpecifiers() {
    let cases: [InvalidSyntaxCase] = [
      InvalidSyntaxCase(
        label: "単一不正指定子の両側一致 (%'d)",
        ja: "%'d", en: "%'d", expected: [.malformedPercent, .malformedPercent]),
      InvalidSyntaxCase(
        label: "単一不正指定子と素文言 (%'d)", ja: "%'d", en: "Hide", expected: [.malformedPercent]),
      InvalidSyntaxCase(
        label: "非対応 %n (両側)",
        ja: "%n", en: "%n", expected: [.malformedPercent, .malformedPercent]),
      InvalidSyntaxCase(
        label: "不正位置構文 (%-1$@)",
        ja: "%-1$@", en: "%-1$@", expected: [.malformedPercent, .malformedPercent]),
      InvalidSyntaxCase(
        label: "非対応修飾子 (%l@)",
        ja: "%l@", en: "%l@", expected: [.malformedPercent, .malformedPercent]),
      InvalidSyntaxCase(
        label: "Foundation 非対応の # フラグ付き %@ (%#@)",
        ja: "%#@", en: "%#@", expected: [.malformedPercent, .malformedPercent]),
      InvalidSyntaxCase(
        label: "Foundation 非対応の stringsdict 変数 (%#@foo@)",
        ja: "%#@foo@", en: "%#@foo@", expected: [.malformedPercent, .malformedPercent]),
      InvalidSyntaxCase(
        label: "位置指定の # フラグ付き %@ (%1$#@)",
        ja: "%1$#@", en: "%1$#@", expected: [.malformedPercent, .malformedPercent]),
      InvalidSyntaxCase(
        label: "非対応 %lc (両側)",
        ja: "%lc", en: "%lc", expected: [.malformedPercent, .malformedPercent]),
      InvalidSyntaxCase(
        label: "非対応 %ls (両側)",
        ja: "%ls", en: "%ls", expected: [.malformedPercent, .malformedPercent]),
      InvalidSyntaxCase(
        label: "旧 BSD %D/%U/%O",
        ja: "%D %U %O", en: "%D %U %O", expected: [.malformedPercent, .malformedPercent]),
    ]
    assertInvalidSyntaxCases(cases)
  }

  private func assertInvalidSyntaxCases(_ cases: [InvalidSyntaxCase]) {
    for c in cases {
      let failures = FormatSpecifierValidator.validate([(.ja, c.ja), (.en, c.en)])
      XCTAssertEqual(
        failures.map(\.kind), c.expected, "\(c.label) の失敗種別が期待と異なる: \(failures)")
    }
  }
}
