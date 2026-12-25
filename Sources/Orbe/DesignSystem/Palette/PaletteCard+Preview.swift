import SwiftUI

#if DEBUG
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
    HStack(alignment: .top, spacing: Theme.Space.phrase) {
      PaletteCard(model: capPreviewModel(fieldVisible: true), maxHeight: 512)
      PaletteCard(model: capPreviewModel(fieldVisible: false), maxHeight: 512)
    }
    .padding(Theme.Space.phrase)
    .frame(width: 820, height: 560)
    .background(Color.theme.bgSunken)
  }
#endif
