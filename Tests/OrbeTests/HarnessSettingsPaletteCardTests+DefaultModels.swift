import AppKit
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

/// 「ハーネスの既定モデル」2 段目の実窓 `PaletteCard` 契約——フォーカス遷移・`←`/`→` 非離脱・
/// リピート `Enter` および IME 変換中 `Enter` の誤確定遮断と、狭幅カードでのヘッダー幅配分
/// （パンくず・入力欄最小幅・長い右端スコープピルの非切り詰めと 1 行非重複収まり）を守る。
///
/// 壊れると何が起きるか: 1 段目から 2 段目へ潜った直後に入力欄へ焦点が入らない・`←` で離脱する・
/// IME 変換確定やキーリピート `Enter` で意図しないモデルが保存される、または狭いパレット幅で
/// 「この workspace · 上書き」ピルが早期省略されたり入力欄が潰れて文字切れが再発する。
extension HarnessSettingsPaletteCardTests {
  /// 実窓 `PaletteCard` 上で root → 1 段目 → 2 段目へ潜ったとき、入力欄への焦点移行・`←`/`→` の
  /// カーソル移動維持・リピート `Enter` 遮断・IME 変換中の `↓`/`Esc` 保護・通常 `Enter` 確定と復帰を検証する。
  func testDefaultModelPickerFocusKeysImeAndRepeatReturnGuard() throws {
    let settings = makeDefaultModelsCardPalette()
    var applied: [SettingChange] = []
    settings.onApply = { change, _ in applied.append(change) }
    let window = mount(settings.render)
    settings.focus()
    flush(window)

    // root → 1 段目（入力欄なし）→ 2 段目（claude・入力欄あり）へ実 Enter で遷移。
    settings.render.selected = try XCTUnwrap(settings.rootRowIndex(for: .harnessDefaultModels))
    flush(window)
    awaitFieldFocus(window)
    send(36, "\r", to: window)
    XCTAssertEqual(settings.render.breadcrumb, "‹ ハーネスの既定モデル")
    send(36, "\r", to: window)
    XCTAssertEqual(settings.render.breadcrumb, "‹ claude")
    awaitFieldFocus(window)
    let textView = try XCTUnwrap(window.firstResponder as? NSTextView)

    // IME 変換中は ↓ で選択行が動かず、Esc でも 1 段目へ戻らない（対: 変換解除後は ↓ で動く）。
    XCTAssertEqual(settings.render.selected, 0)
    setComposing("かん", in: textView)
    send(125, "\u{F701}", [.numericPad, .function], to: window)
    XCTAssertEqual(settings.render.selected, 0, "IME 変換中の ↓ で候補行が動かない")
    setComposing("かん", in: textView)
    send(53, "\u{1B}", to: window)
    XCTAssertEqual(settings.render.breadcrumb, "‹ claude", "IME 変換中の Esc で 1 段目へ戻らない")
    textView.unmarkText()
    textView.string = ""
    settings.render.query = ""
    settings.render.onQueryChange()
    flush(window)
    send(125, "\u{F701}", [.numericPad, .function], to: window)
    XCTAssertEqual(settings.render.selected, 1, "対: 変換解除後の ↓ で候補行が動く")

    // 打鍵と ←/→ が入力欄で処理され 2 段目から離脱せず、リピート Enter は遮断される。
    send(0, "a", to: window)
    send(11, "b", to: window)
    XCTAssertEqual(settings.render.query, "ab")
    send(123, "\u{F702}", to: window)
    send(124, "\u{F703}", to: window)
    XCTAssertEqual(settings.render.breadcrumb, "‹ claude", "←/→ は入力欄カーソル移動で離脱しない")
    send(36, "\r", repeating: true, to: window)
    XCTAssertTrue(applied.isEmpty, "リピート Enter で既定モデルを確定保存しない")

    // 対: 通常 Enter で自由入力モデルを保存して 1 段目へ戻り、1 段目の ← で root へ戻る。
    send(36, "\r", to: window)
    XCTAssertEqual(applied.last, SettingChange(SettingKeys.harnessDefaultModelClaude, "ab"))
    XCTAssertEqual(settings.render.breadcrumb, "‹ ハーネスの既定モデル")
    send(123, "\u{F702}", to: window)
    XCTAssertNil(settings.render.breadcrumb)
  }

  private func makeDefaultModelsCardPalette() -> SettingsPaletteModel {
    let claudeOpts = [
      HarnessModelCatalogOption(
        value: "claude-opus-4-6", displayName: "Claude Opus 4.6", displayValue: "claude-opus-4-6"),
      HarnessModelCatalogOption(
        value: "claude-sonnet-4-5", displayName: "Claude Sonnet 4.5",
        displayValue: "claude-sonnet-4-5"),
    ]
    return SettingsPaletteModel(
      values: ScopedSettingsValues(scope: .global),
      fontNames: ["Menlo"], agents: ["claude", "codex", "agy"],
      localization: LocalizationStore(language: .ja),
      harnessModelCatalog: { eff in
        HarnessModelCatalog.build(
          settings: eff, adapterStatuses: [:],
          resolvedOptions: [
            .claude: HarnessModelCatalogResolvedOptions(source: .cached, options: claudeOpts)
          ])
      })
  }

  private func setComposing(_ text: String, in textView: NSTextView) {
    textView.setMarkedText(
      text, selectedRange: NSRange(location: text.utf16.count, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0))
  }

  /// 日英両言語の 2 段目 workspace 上書き表示で、狭幅 `PaletteCard`（460pt）でもパンくず・入力欄・
  /// 右端スコープピルが 1 行非重複でカード幅内に収まり、入力欄は最小幅（92pt 契約）を保ち、
  /// 右端ピルは余裕幅（800pt）と同じ自然幅を保って早期省略されないことを実描画 AX ツリーで検証する。
  func testDefaultModelPickerHeaderLayoutKeepsFieldAndScopePillUnclipped() throws {
    enableSwiftUIAccessibility()
    for language in [Language.ja, .en] {
      try assertHeaderLayoutFitsWithoutClipping(language: language)
    }
  }

  private func assertHeaderLayoutFitsWithoutClipping(language: Language) throws {
    let l10n = LocalizationStore(language: language)
    var override = SettingsLayer()
    override[SettingKeys.harnessDefaultModelClaude] = "claude-sonnet-4-5"
    let settings = SettingsPaletteModel(
      values: ScopedSettingsValues(scope: .workspace, override: override),
      fontNames: ["Menlo"], agents: ["claude", "codex", "agy"],
      localization: l10n)
    settings.drillIntoHarnessDefaultModels()
    settings.drillIntoHarnessDefaultModel(.claude)

    let expectedCrumb = l10n.format(.settingsHarnessDefaultModelBreadcrumb, "claude")
    let expectedPill = l10n.string(.settingsAgentCmdScopeOverride)

    struct HeaderLayout {
      let window: NSWindow
      let crumb: AXNode
      let field: AXNode
      let pill: AXNode
    }

    func renderHeader(width: CGFloat) throws -> HeaderLayout {
      let card = PaletteCard(model: settings.render, maxHeight: 340)
        .frame(width: width)
        .environment(\.localization, l10n)
      let win = host(NSHostingView(rootView: card), size: NSSize(width: width, height: 340))
      let nodes = try accessibilityNodes(in: win)
      let crumb = try XCTUnwrap(findTextNode(expectedCrumb, in: nodes)?.node, "\(language): パンくず")
      let field = try XCTUnwrap(nodes.first { $0.role == .textField }, "\(language): 入力欄")
      let pill = try XCTUnwrap(findTextNode(expectedPill, in: nodes)?.node, "\(language): 右端ピル")
      return HeaderLayout(window: win, crumb: crumb, field: field, pill: pill)
    }

    let wide = try renderHeader(width: 800)
    let narrow = try renderHeader(width: 460)

    XCTAssertLessThan(narrow.crumb.frame.height, 30, "\(language): パンくず 1 行")
    XCTAssertLessThan(narrow.field.frame.height, 30, "\(language): 入力欄 1 行")
    XCTAssertLessThan(narrow.pill.frame.height, 30, "\(language): ピル 1 行")
    XCTAssertLessThanOrEqual(
      narrow.crumb.frame.maxX, narrow.field.frame.minX + 1.0, "\(language): パンくずと入力欄が重ならない")
    XCTAssertLessThanOrEqual(
      narrow.field.frame.maxX, narrow.pill.frame.minX + 1.0, "\(language): 入力欄とピルが重ならない")
    XCTAssertLessThanOrEqual(
      narrow.pill.frame.maxX, narrow.window.frame.maxX + 0.5, "\(language): ピルがカード右端内に収まる")
    XCTAssertGreaterThanOrEqual(
      narrow.field.frame.width, 90, "\(language): 入力欄が最小幅 92pt 付近を下回らない")
    XCTAssertEqual(
      narrow.pill.frame.width, wide.pill.frame.width, accuracy: 2.0,
      "\(language): 狭幅でも右端ピルが入力欄との折半で早期省略されない")
  }
}
