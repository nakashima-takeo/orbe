import AppKit
import OrbeSound
import SwiftUI
import XCTest

@testable import Orbe

@MainActor
final class PaletteFitTests: OrbeTestCase {
  private let sampleChrome: CGFloat = 83

  func testLayoutYieldsMarginsProportionally() {
    let chrome = sampleChrome
    for windowHeight in [CGFloat(160), 140, 120, 100, 90] {
      let layout = PaletteOverlay.layout(windowHeight: windowHeight, chromeHeight: chrome)
      XCTAssertEqual(
        layout.top / layout.bottom, 66 / 16, accuracy: 0.001,
        "窓 \(windowHeight): 余白は 66:16 の比を保つ")
      XCTAssertEqual(
        layout.maxHeight, chrome, accuracy: 0.001,
        "窓 \(windowHeight): カードは chrome を下回らない")
    }
  }

  func testLayoutIsMonotonicInWindowHeight() {
    var previous: CGFloat = -1
    for height in stride(from: CGFloat(0), through: 700, by: 5) {
      let layout = PaletteOverlay.layout(windowHeight: height, chromeHeight: sampleChrome)
      XCTAssertGreaterThanOrEqual(layout.maxHeight, previous - 0.001, "窓高 \(height) で上限が縮んだ")
      XCTAssertLessThanOrEqual(layout.maxHeight, height, "上限は窓を超えない")
      XCTAssertGreaterThanOrEqual(layout.maxHeight, 0, "窓高 \(height) で上限が負になった")
      previous = layout.maxHeight
    }
  }

  func testChromeProbeCoversEveryChromeSlot() {
    for (name, model) in fitCases() {
      let probed = probedChromeHeight(model)
      XCTAssertEqual(
        probed, measuredChromeHeight(model), accuracy: 1,
        "\(name): プローブが chrome を測り漏らしている（本番はこの差だけリストを過大に取る）")
    }
  }

  func testCardFitsWindowForEveryFace() {
    for (name, model) in fitCases() {
      let chrome = measuredChromeHeight(model)
      XCTAssertGreaterThan(chrome, 0, "\(name): chrome が測れていない")
      for windowHeight in stride(from: CGFloat(60), through: 800, by: 10) {
        let layout = PaletteOverlay.layout(windowHeight: windowHeight, chromeHeight: chrome)
        let card = cardHeight(model, chromeHeight: chrome, maxHeight: layout.maxHeight)
        guard windowHeight >= chrome else {
          XCTAssertEqual(
            card, chrome, accuracy: 0.001,
            "\(name) / 窓 \(windowHeight): 退化域ではカードは chrome のまま（窓が切る）")
          continue
        }
        XCTAssertLessThanOrEqual(
          card + layout.top + layout.bottom, windowHeight + 0.001,
          "\(name) / 窓 \(windowHeight): カード \(card) ＋ 余白が窓を突き抜けた")
        XCTAssertLessThanOrEqual(
          card, layout.maxHeight + 0.001, "\(name) / 窓 \(windowHeight): カードが上限を超えた")
      }
    }
  }

  func testCardStopsAtContentWhenWindowIsGenerous() {
    for (name, model) in fitCases() {
      let height = renderedHeight(model, maxHeight: 2000)
      XCTAssertGreaterThan(height, 0, "\(name): 潰れた")
      if model.customBody != nil {
        XCTAssertLessThan(height, 1000, "\(name): customBody が窓提案 2000pt まで膨らんだ（実測 \(height)）")
      } else {
        let ceiling =
          measuredChromeHeight(model) + PaletteCard.capHeight + PaletteCard.listPadding * 2
        XCTAssertLessThanOrEqual(
          height, ceiling + 0.001, "\(name): 内容を超えて伸びた（実測 \(height) / 天井 \(ceiling)）")
      }
    }
  }

  func testCustomBodyIsNotClippedToListCapHeight() {
    let model = PaletteModel()
    model.breadcrumb = "‹ 起動コマンド"
    model.hint = "esc 戻る"
    model.customBody = AnyView(Color.clear.frame(height: 400))
    let chrome = measuredChromeHeight(model)
    let height = renderedHeight(model, maxHeight: 800)
    XCTAssertGreaterThan(
      height, chrome + PaletteCard.capHeight + 50,
      "customBody 面は行リスト上限 320pt で切られない")
  }

  func testCombinedRowsAndCustomBodyUsesWindowMaxHeightInsteadOfListCap() {
    let model = PaletteModel()
    model.breadcrumb = "‹ ACP アダプタ › claude"
    model.hint = "↑↓ 選択   ↵ 実行"
    model.rows = (0..<4).map { PaletteModel.RowItem(label: "操作 \($0)") }
    model.customBody = AnyView(Color.clear.frame(height: 360))
    let chrome = measuredChromeHeight(model)
    let height = renderedHeight(model, maxHeight: 800)
    XCTAssertGreaterThan(
      height, chrome + PaletteCard.capHeight + 50,
      "rows + customBody 併存面は行リスト上限 320pt で切られない")
    XCTAssertLessThanOrEqual(height, 800, "窓上限を超えない")
  }

  private func cardHeight(_ model: PaletteModel, chromeHeight: CGFloat, maxHeight: CGFloat)
    -> CGFloat
  {
    if model.customBody != nil {
      return chromeHeight
        + PaletteCard.customBodyMaxHeight(maxHeight: maxHeight, chromeHeight: chromeHeight)
    }
    let list = PaletteCard.listMaxHeight(maxHeight: maxHeight, chromeHeight: chromeHeight)
    return list > 0 ? chromeHeight + list + PaletteCard.listPadding * 2 : chromeHeight
  }

  private func measuredChromeHeight(_ model: PaletteModel) -> CGFloat {
    let rows = model.rows
    let customBody = model.customBody
    let isCustomOnly = customBody != nil && rows.isEmpty
    model.rows = rows.filter(\.pinned)
    model.customBody = isCustomOnly ? AnyView(Color.clear.frame(height: 0)) : nil
    defer {
      model.rows = rows
      model.customBody = customBody
    }
    return renderedHeight(model, maxHeight: 2000)
  }

  private func probedChromeHeight(_ model: PaletteModel) -> CGFloat {
    let box = ChromeProbeBox()
    _ = renderedHeight(
      PaletteCard(model: model, maxHeight: 2000)
        .onPreferenceChange(ChromeHeightKey.self) { box.value = $0 },
      maxHeight: 2000)
    return box.value
  }

  @MainActor private final class ChromeProbeBox {
    var value: CGFloat = -1
  }

  private func fitCases() -> [(String, PaletteModel)] {
    [
      ("combined_detail", combinedDetailModel()),
      ("agent_launch_commands", settingsModel { drill($0, into: "エージェントの起動コマンド") }),
      ("sound", settingsModel { drill($0, into: "通知音") }),
      ("font", settingsModel { drill($0, into: "フォント ") }),
      ("settings_root", settingsModel { _ in }),
      ("rename", renameModel()),
      ("pinned_row", pinnedRowModel()),
    ]
  }

  private func pinnedRowModel() -> PaletteModel {
    let model = PaletteModel()
    model.fieldVisible = false
    model.breadcrumb = "attention"
    model.hint = "↵ ジョブの一覧へ"
    model.rows =
      (0..<30).map { .init(label: "行 \($0)") } + [.init(label: "ジョブ", pinned: true)]
    return model
  }

  private func combinedDetailModel() -> PaletteModel {
    let model = PaletteModel()
    model.fieldVisible = false
    model.breadcrumb = "‹ ACP アダプタ › claude"
    model.segments = [
      .init(id: "claude", label: "claude", indicator: .saved, active: true),
      .init(id: "codex", label: "codex", indicator: .none, active: false),
      .init(id: "agy", label: "agy", indicator: .none, active: false),
    ]
    model.caption = "管理導入 v1.0.0 · Registry v1.0.0（最新）"
    model.rows = [
      .init(label: "操作", chevron: false, enabled: false, sectionHeader: true),
      .init(label: "公式 Registry を再確認"),
      .init(label: "カスタムコマンドを編集", chevron: true),
      .init(label: "管理導入を削除"),
    ]
    model.customBody = AnyView(Color.clear.frame(height: 360))
    model.hint = "↑↓ 選択   ↵ 実行   tab 切替   esc 戻る"
    return model
  }

  private func drill(_ settings: SettingsPaletteModel, into labelPrefix: String) {
    guard let index = settings.render.rows.firstIndex(where: { $0.label.hasPrefix(labelPrefix) })
    else { return XCTFail("設定 root に「\(labelPrefix)」で始まる行が無い") }
    settings.render.selected = index
    settings.render.onActivate()
  }

  private func settingsModel(_ configure: (SettingsPaletteModel) -> Void) -> PaletteModel {
    var global = SettingsLayer()
    global[SettingKeys.fontSize] = 14
    global[SettingKeys.backgroundOpacity] = 90
    global[SettingKeys.backgroundBlur] = false
    global[SettingKeys.cursorStyleBlink] = false
    global[SettingKeys.defaultAgent] = "claude"
    global[SettingKeys.notificationSound] = .preset(.glass)
    let settings = SettingsPaletteModel(
      values: ScopedSettingsValues(global: global),
      fontNames: ["Menlo", "Monaco", "SF Mono", "JetBrainsMono Nerd Font Mono"],
      agents: ["claude", "codex", "agy"],
      localization: LocalizationStore(language: .ja))
    settings.schedulePreviewEnd = { _, _ in }
    configure(settings)
    return settings.render
  }

  private func renameModel() -> PaletteModel {
    let model = PaletteModel()
    model.fieldVisible = true
    model.query = "infra-experiments"
    model.hint = "↵ 確定   esc 取消"
    return model
  }

  private func renderedHeight(_ model: PaletteModel, maxHeight: CGFloat) -> CGFloat {
    renderedHeight(PaletteCard(model: model, maxHeight: maxHeight), maxHeight: maxHeight)
  }

  private func renderedHeight(_ card: some View, maxHeight: CGFloat) -> CGFloat {
    let host = NSHostingView(rootView: card.frame(width: 560))
    host.frame = NSRect(x: 0, y: 0, width: 560, height: maxHeight)
    let window = NSWindow(
      contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
    window.contentView = host
    holdUntilTestEnds(window)
    host.layoutSubtreeIfNeeded()
    host.layoutSubtreeIfNeeded()
    return host.fittingSize.height
  }
}
