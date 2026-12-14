import SwiftUI

#if DEBUG
  /// cap＋内部スクロール＋行を狭めた見た目の検証用。18 行・チップ付き・選択は下方（onAppear の scrollTo 追従）。
  private func capPreviewModel(fieldVisible: Bool) -> PaletteModel {
    let model = PaletteModel()
    model.fieldVisible = fieldVisible
    model.placeholder = fieldVisible ? "Switch workspace" : ""
    model.hint =
      fieldVisible ? "↵ Switch/Create   → Details   esc Close" : "↵ Launch   → Details   esc Close"
    let rollups: [[(state: String, count: Int)]] = [
      [("working", 2), ("waiting", 1)], [("done", 4)], [], [("idle", 1)],
    ]
    model.rows = (0..<18).map { i in
      let name = "workspace-\(String(format: "%02d", i))"
      return .init(
        label: name, dimmed: i % 7 == 6,
        customContent: AnyView(
          WorkspaceSwitcherRow(
            name: name, rollup: rollups[i % rollups.count], path: "~/dev/\(name)")))
    }
    model.selected = 14
    return model
  }

  #Preview("PaletteCard — cap / scroll / slim") {
    // ステージ 560 − 上下 padding 24×2 ＝ カードが使える高さ（呼び出し側が窓を見る契約）。
    HStack(alignment: .top, spacing: Theme.Space.phrase) {
      PaletteCard(model: capPreviewModel(fieldVisible: true), maxHeight: 512)
      PaletteCard(model: capPreviewModel(fieldVisible: false), maxHeight: 512)
    }
    .padding(Theme.Space.phrase)
    .frame(width: 820, height: 560)
    .background(Color.theme.bgSunken)
  }
#endif
