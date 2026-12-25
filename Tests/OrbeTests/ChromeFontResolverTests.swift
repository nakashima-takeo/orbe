import AppKit
import XCTest

@testable import Orbe

final class ChromeFontResolverTests: OrbeTestCase {

  private let base = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)

  func testNeedsAssignmentFalseForPlainText() {
    XCTAssertFalse(TitleGlyphs.needsAssignment("let x = 1  // plain"))
    XCTAssertFalse(TitleGlyphs.needsAssignment("日本語のパス/ファイル名.swift"))
    XCTAssertFalse(TitleGlyphs.needsAssignment(""))
  }

  func testNeedsAssignmentTrueForGlyphTargets() {
    XCTAssertTrue(TitleGlyphs.needsAssignment("fix 😀 bug"))
    XCTAssertTrue(TitleGlyphs.needsAssignment("✳ Claude"), "VS16 昇格対象（text 既定の emoji 可能記号）")
    XCTAssertTrue(TitleGlyphs.needsAssignment("\u{E0A0} branch"), "Nerd（私用領域）")
    XCTAssertTrue(TitleGlyphs.needsAssignment("⣷ spinner"), "点字")
  }

  func testAttributedWithNilEmojiLeavesRunsUnassigned() {
    let out = TitleGlyphs.attributed("a😀b", base: base, emoji: nil)
    for run in out.runs {
      XCTAssertNil(run.font, "割り当てなし＝全 run 無指定")
    }
  }

  func testAttributedAssignsFontOnlyToEmojiRun() throws {
    let emoji = try XCTUnwrap(NSFont(name: "Menlo", size: 12))
    let out = TitleGlyphs.attributed("a😀", base: base, emoji: emoji)
    let assigned = out.runs.filter { $0.font != nil }
    XCTAssertEqual(assigned.count, 1, "絵文字 run にだけフォントが乗る")
    XCTAssertEqual(String(out.runs.first { $0.font != nil }.map { out[$0.range] }!.characters), "😀")
  }

  func testAttributedPromotesTextSymbolWithVS16() throws {
    let emoji = try XCTUnwrap(NSFont(name: "Menlo", size: 12))
    let out = TitleGlyphs.attributed("✳", base: base, emoji: emoji)
    XCTAssertEqual(String(out.characters), "✳\u{FE0F}", "VS16 を付与してカラー presentation へ昇格")
    XCTAssertEqual(out.runs.filter { $0.font != nil }.count, 1, "昇格記号が emoji run としてフォント割り当て")
  }

  @MainActor
  func testTabTitleFontSettingDrivesResolver() {
    let wc = WindowController()
    wc.settingsStore.applyGlobal(SettingChange(SettingKeys.tabTitleFontFamily, "Menlo"))
    wc.applyActiveWorkspaceConfig()
    XCTAssertEqual(wc.fontResolver.tabTitleFont.familyName, "Menlo")
    XCTAssertEqual(wc.fontResolver.tabTitleFont.pointSize, 11, "タブタイトルは 11pt 固定")

    wc.settingsStore.applyGlobal(SettingChange(SettingKeys.tabTitleFontFamily, "存在しない名前"))
    wc.applyActiveWorkspaceConfig()
    XCTAssertEqual(
      wc.fontResolver.tabTitleFont, Theme.Typography.chrome, "解決不能名は既定へ退避（クラッシュしない）")

    wc.settingsStore.applyGlobal(SettingChange(id: .tabTitleFontFamily, value: nil))
    wc.applyActiveWorkspaceConfig()
    XCTAssertEqual(wc.fontResolver.tabTitleFont, Theme.Typography.chrome, "解除＝既定へ")
  }
}
