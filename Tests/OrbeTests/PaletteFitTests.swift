import AppKit
import OrbeSound
import SwiftUI
import XCTest

@testable import Orbe

/// 「パレットの器は窓に収まる」という契約の検証。4 段で押さえる:
///
/// 1. **逆算そのもの**（`PaletteOverlay.layout`）を代数で。余白が同じ比率で詰まること・上限が
///    窓高について単調で窓を超えず負にならないことを、描画に依らず固定する。
/// 2. **プローブの被覆**——本番が引く chrome（プローブを当てたスロットの和）が、実描画で測った
///    chrome そのものと一致すること。ここが代数と実体の唯一の接合で、覆い漏れたスロットがあれば
///    そのぶんだけ本番はリストを過大に取る。代数からは原理的に届かない。
/// 3. **実測 chrome を通した鎖**——2 の値を 1 の逆算へ通し、「窓 → 余白 → カード上限 → リスト上限
///    → カード高」が窓を超えないことを面ごとに確かめる。
/// 4. **実描画で内容ぶんに止まること**——窓が余ってもカードが提案された高さまで伸びない。
///
/// カード全体の `.frame(maxHeight:)` は ideal を上限で**丸めた**値を `fittingSize` に返すため、
/// 内側が上限を超えていても実描画の高さは常に上限どおりに見える（丸めではなく切り取りになる）。
/// 超過の有無は 2＋3 で押さえ、切り取られていない見え方は gallery の `palette_fit_*` が撮る。
/// ビュー階層を歩いて実 frame を拾う方向へは行かない（脆く、腐る）。
@MainActor
final class PaletteFitTests: OrbeTestCase {
  /// 代数の検証に使う chrome。逆算は chrome の**値に依らず**成り立つので実測値である必要はない
  /// （実測は面ごとに違う——設定 root / フォント / 改名が 84、通知音が 143）。ただし下の窓高の
  /// 並びは「窓が chrome ＋ 余白 82 を割る」領域を狙って選んであるので、ここを動かすなら一緒に動かす。
  private let sampleChrome: CGFloat = 83

  // MARK: - 1. 逆算の代数

  /// 窓が chrome ＋ 余白を割ると、上下が**同じ比率で**詰まる（片側だけ潰れない）。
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

  /// 窓を高くして上限が縮むことは無い（連続なドラッグでカードが跳ねない）。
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

  // MARK: - 2. プローブの被覆（代数と実体の接合）

  /// 本番が `maxHeight` から引く chrome は**プローブを当てたスロットの和**（`ChromeHeightKey` の
  /// 遡上値）で、行を落として測った実描画高＝chrome そのものとは別経路で出る。両者が一致しなければ、
  /// 覆い漏れたスロットのぶんだけ本番はリストを過大に取り、カードが窓を突き抜ける。
  /// 下の代数（3）は chrome の値を所与として組むので、この一致だけは直接見るしかない。
  func testChromeProbeCoversEveryChromeSlot() {
    for (name, model) in fitCases() {
      let probed = probedChromeHeight(model)
      XCTAssertEqual(
        probed, measuredChromeHeight(model), accuracy: 1,
        "\(name): プローブが chrome を測り漏らしている（本番はこの差だけリストを過大に取る）")
    }
  }

  // MARK: - 3. 実測 chrome を通した鎖

  /// 面ごとに chrome を実描画で測り、窓高 → 余白 → カード上限 → リスト上限 → カード高を組み上げて、
  /// **ヘッダとヒントが入る限りカードが窓を超えない**ことを確かめる。面は 通知音（最も背が高い＝
  /// セグメント＋一文＋多数行・cap 到達）・フォント（cap 未満でハグ）・設定 root（cap 到達）・
  /// 改名（行ゼロ＝chrome だけ）。
  /// chrome すら入らない窓は器の側で救う対象ではない（＝退化域）ので、そこではカードが chrome の
  /// ままであること（それ以上は縮まないこと）だけを確かめる。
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

  /// 窓が chrome ＋ 余白を割っても chrome は縮まない＝縮むのは行リスト・カスタム本文だけ。
  func testOnlyTheListShrinks() {
    for (name, model) in fitCases() {
      let chrome = measuredChromeHeight(model)
      let floor = PaletteOverlay.layout(windowHeight: chrome + 4, chromeHeight: chrome)
      XCTAssertEqual(
        cardHeight(model, chromeHeight: chrome, maxHeight: floor.maxHeight), chrome,
        accuracy: 0.001,
        "\(name): 退化域の手前ではヘッダとヒントだけが残る（chrome 実測 \(chrome)）")
    }
  }

  // MARK: - 4. 実描画で内容ぶんに止まること

  /// 窓が余ってもカードは提案された高さまで伸びず、**内容ぶんで止まる**。
  /// 面ごとの天井は、リスト面なら「chrome ＋ リスト上限 ＋ 帯の余白」、customBody 面は
  /// 320pt で切られずに内容高で止まりつつ 2000pt まで膨らまないことを確かめる。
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

  /// customBody 面は行リスト用の `capHeight = 320` に縛られず、十分な窓高では 320pt を超える本文をそのまま見せる。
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

  /// 行リストと `customBody` を併存させる面も固定上限 320pt ではなく `customBodyMaxHeight` を適用する。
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

  // MARK: - 補助

  /// カード高の組み立て（実描画の逆——`fittingSize` は上限で丸めた値しか返さないため、
  /// 「超過していないか」はここで組んで確かめる）。リストの取り分が 0 なら帯ごと畳む。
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

  /// 面の chrome 高の実測。行やカスタム本文の高さを 0 に落とせばカードは chrome そのものになる。
  /// `isCustomOnly`（`customBody != nil && rows.isEmpty`）の面だけ `customBody` を残して高さを 0 にし、
  /// `rows`＋`customBody` 併存面では `customBody = nil` にしてセグメント余白条件を本番と一致させる。
  private func measuredChromeHeight(_ model: PaletteModel) -> CGFloat {
    let rows = model.rows
    let customBody = model.customBody
    let isCustomOnly = customBody != nil && rows.isEmpty
    model.rows = []
    model.customBody = isCustomOnly ? AnyView(Color.clear.frame(height: 0)) : nil
    defer {
      model.rows = rows
      model.customBody = customBody
    }
    return renderedHeight(model, maxHeight: 2000)
  }

  /// カードから遡上する `ChromeHeightKey` の合算値＝**本番が `maxHeight` から引く chrome**。
  /// `.onPreferenceChange` はカード自身が読んでも伝播を止めないので、外から重ねて掴める
  /// （`PaletteOverlay` が overlay 側で受け取っているのと同じ性質）。
  private func probedChromeHeight(_ model: PaletteModel) -> CGFloat {
    let box = ChromeProbeBox()
    _ = renderedHeight(
      PaletteCard(model: model, maxHeight: 2000)
        .onPreferenceChange(ChromeHeightKey.self) { box.value = $0 },
      maxHeight: 2000)
    return box.value
  }

  /// preference の遡上値をビューの外へ持ち出す箱。
  @MainActor private final class ChromeProbeBox {
    var value: CGFloat = -1
  }

  /// 検証に使う面。`maxHeight` を絞ったときの振る舞いが面の構成（セグメント・一文・行数）で変わるため、
  /// 背の高い順に代表を並べる。
  private func fitCases() -> [(String, PaletteModel)] {
    [
      ("combined_detail", combinedDetailModel()),
      ("agent_launch_commands", settingsModel { drill($0, into: "エージェントの起動コマンド") }),
      ("sound", settingsModel { drill($0, into: "通知音") }),
      ("font", settingsModel { drill($0, into: "フォント ") }),
      ("settings_root", settingsModel { _ in }),
      ("rename", renameModel()),
    ]
  }

  /// セグメント・キャプション・行リスト・`customBody` をすべて備えた併存面（ACP アダプタ詳細と同型）。
  private func combinedDetailModel() -> PaletteModel {
    let model = PaletteModel()
    model.fieldVisible = false
    model.breadcrumb = "‹ ACP アダプタ › claude"
    model.segments = [
      .init(label: "claude", indicator: .saved, active: true),
      .init(label: "codex", indicator: .none, active: false),
      .init(label: "agy", indicator: .none, active: false),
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

  /// 面へは行ラベルで潜る（添字だと設定行が 1 本増えただけで別の面を測り始め、テストが黙って嘘をつく）。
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

  /// 行ゼロの面（入力欄だけのプロンプト）。リストを縮める余地が最初から無い最小の器。
  private func renameModel() -> PaletteModel {
    let model = PaletteModel()
    model.fieldVisible = true
    model.query = "infra-experiments"
    model.hint = "↵ 確定   esc 取消"
    return model
  }

  /// カードを実描画し、上限で丸めた高さを返す（`.frame(maxHeight:)` は ideal を上限で丸める）。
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
    // chrome の実測は preference で遡上し、次のレイアウトでリスト上限へ反映される。
    host.layoutSubtreeIfNeeded()
    return host.fittingSize.height
  }
}
