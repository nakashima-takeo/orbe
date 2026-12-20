import AppKit
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

/// 実ウィンドウ `PaletteCard` の行とピッカーの契約——非活性カスタム行のタップ遮断と減光しない描画、`queryField` の
/// `.onSubmitIgnoringKeyRepeat` によるリピート `Enter` の誤確定遮断——を守る。
extension HarnessSettingsPaletteCardTests {
  /// 実ウィンドウ `PaletteCard` の `customContent` 行で、`enabled == false` の行への実マウスクリックが
  /// `onTapRow` を一切呼ばず遮断される一方、`enabled == true` の行は正常に反応することを検証する。
  func testPaletteCardBlocksDisabledCustomRowTapAndAllowsEnabledCustomRowTap() throws {
    enableSwiftUIAccessibility()
    let model = PaletteModel()
    model.fieldVisible = false
    var tappedIndices: [Int] = []
    model.onTapRow = { tappedIndices.append($0) }
    model.rows = [
      PaletteModel.RowItem(
        label: "disabled-custom", enabled: false,
        customContent: AnyView(
          HarnessSettingsRowContent(title: "DISABLED_CUSTOM_ROW", showsChevron: true))),
      PaletteModel.RowItem(
        label: "enabled-custom", enabled: true,
        customContent: AnyView(
          HarnessSettingsRowContent(title: "ENABLED_CUSTOM_ROW", showsChevron: true))),
    ]

    let window = mount(model)
    placeOffscreen(window)
    let nodes = try accessibilityNodes(in: window)

    let disabledText = try XCTUnwrap(
      nodes.first { $0.stringValue == "DISABLED_CUSTOM_ROW" || $0.title == "DISABLED_CUSTOM_ROW" })
    let enabledText = try XCTUnwrap(
      nodes.first { $0.stringValue == "ENABLED_CUSTOM_ROW" || $0.title == "ENABLED_CUSTOM_ROW" })

    let disabledPt = window.convertPoint(
      fromScreen: NSPoint(x: disabledText.frame.midX, y: disabledText.frame.midY))
    click(disabledPt, in: window)
    XCTAssertTrue(tappedIndices.isEmpty, "非活性カスタム行の実クリックでは onTapRow を呼ばない")

    let enabledPt = window.convertPoint(
      fromScreen: NSPoint(x: enabledText.frame.midX, y: enabledText.frame.midY))
    click(enabledPt, in: window)
    XCTAssertEqual(tappedIndices, [1], "対照: 活性カスタム行の実クリックでは onTapRow が発火する")
  }

  /// `enabled: false, dimmed: false` のカスタム行（アップデートの版数行・優先順の継承情報行）を、`enabled: true` と
  /// 同じ明るさで描き、一律に減光しない。
  func testPaletteCardDoesNotDimDisabledCustomRow() throws {
    let probe = AnyView(
      Rectangle().fill(Color(nsColor: NSColor(srgbRed: 0, green: 1, blue: 0, alpha: 1)))
        .frame(width: 44, height: 16))
    func model(enabled: Bool) -> PaletteModel {
      let model = PaletteModel()
      model.fieldVisible = false
      model.rows = [
        PaletteModel.RowItem(label: "probe", enabled: enabled, dimmed: false, customContent: probe),
        PaletteModel.RowItem(label: "selected-anchor", enabled: true),
      ]
      model.selected = 1
      return model
    }

    let enabledSignal = try measureGreenProbeSignal(in: model(enabled: true))
    let disabledSignal = try measureGreenProbeSignal(in: model(enabled: false))

    XCTAssertGreaterThan(enabledSignal, 0.35, "前提: 純緑の目印が描画される")
    XCTAssertEqual(disabledSignal, enabledSignal, accuracy: 0.02)
  }

  /// 実ウィンドウ `PaletteCard` の `queryField`（フォールバックの共通ピッカー）でリピート `Enter`（`.repeat`）による
  /// 誤確定を `.onSubmitIgnoringKeyRepeat` が遮断し、通常の `Enter` でのみ保存されることを検証する。
  func testPaletteCardQueryFieldSuppressesRepeatReturnOnModelPicker() throws {
    let store = HarnessConfigStore.open()
    defer { store.close() }
    let repoDir = try makeDir("card-model-repeat", git: true)
    let fx = try makePalette(store: store, dir: repoDir)
    let settings = fx.settings
    let window = fx.window
    let pickerPlaceholder = L10n.string(.settingsHarnessFallbackPickerPlaceholder, .ja)

    settings.openHarnessFallback()
    flush(window)
    settings.render.selected = try XCTUnwrap(
      settings.render.rows.firstIndex { $0.label.hasPrefix("候補を追加") })
    settings.render.onActivate()
    flush(window)
    XCTAssertEqual(settings.render.placeholder, pickerPlaceholder, "前提: 共通ピッカーが開いた")
    awaitFieldFocus(window)

    settings.render.query = "claude claude-repeat-guard"
    settings.render.onQueryChange()
    flush(window)

    // リピート Enter は queryField の .onSubmitIgnoringKeyRepeat で遮断され保存しない。
    send(36, "\r", repeating: true, to: window)
    XCTAssertEqual(store.snapshot().fallback.globalChain, [], "queryField のリピート Enter では候補を確定保存しない")
    XCTAssertEqual(settings.render.placeholder, pickerPlaceholder, "リピート Enter 後は共通ピッカーに留まる")

    // 対照: 通常の Enter では確定保存され優先順の一覧へ戻る。
    send(36, "\r", repeating: false, to: window)
    XCTAssertEqual(
      store.snapshot().fallback.globalChain,
      [HarnessFallbackCandidate(kind: .claude, model: "claude-repeat-guard")],
      "通常 Enter で候補外モデルを保存する")
    XCTAssertNotEqual(settings.render.placeholder, pickerPlaceholder, "保存後は優先順の一覧へ戻る")
  }

  /// 暗い背景に描いたカードの、緑成分が赤成分を上回る量の最大値（純緑の目印の明るさ）。
  private func measureGreenProbeSignal(in model: PaletteModel) throws -> CGFloat {
    let dark = NSAppearance(named: .darkAqua)
    let card = PaletteCard(model: model, maxHeight: 140)
      .frame(width: 240)
      .background(Color.black)
    let view = NSHostingView(rootView: card)
    view.frame = NSRect(x: 0, y: 0, width: 240, height: 140)
    view.appearance = dark
    let window = host(view, size: view.frame.size)
    window.appearance = dark
    flush(window)
    let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
    view.cacheDisplay(in: view.bounds, to: rep)
    var maxSignal: CGFloat = 0
    for y in stride(from: 0, to: rep.pixelsHigh, by: 3) {
      for x in stride(from: 0, to: rep.pixelsWide, by: 3) {
        guard let color = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
        maxSignal = max(maxSignal, color.greenComponent - color.redComponent)
      }
    }
    return maxSignal
  }
}
