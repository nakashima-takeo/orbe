import SwiftUI

@Observable final class LanguageSelectModel {
  var selected: Int
  var focusToken = 0
  var onConfirm: (Language) -> Void = { _ in }

  init(current: Language) {
    selected = Language.allCases.firstIndex(of: current) ?? 0
  }

  func focus() { focusToken &+= 1 }

  func move(_ direction: Int) {
    selected = min(max(0, selected + direction), Language.allCases.count - 1)
  }

  func activate() {
    guard Language.allCases.indices.contains(selected) else { return }
    onConfirm(Language.allCases[selected])
  }

  func activate(at index: Int) {
    guard Language.allCases.indices.contains(index) else { return }
    selected = index
    activate()
  }
}

struct LanguageSelectCard: View {
  @Bindable var model: LanguageSelectModel
  @Environment(\.localization) private var l10n

  var body: some View {
    GlassPanel(level: .settings) {
      VStack(alignment: .leading, spacing: Theme.Space.bar) {
        Text(l10n.string(.languageSelectTitle))
          .font(Font.theme.title)
          .foregroundStyle(Color.theme.textPrimary)

        VStack(spacing: 0) {
          ForEach(Array(Language.allCases.enumerated()), id: \.offset) { i, language in
            PaletteRow(
              title: language.displayName, selected: i == model.selected, showsChevron: false,
              action: { model.activate(at: i) }, onHoverEnter: { model.selected = i })
          }
        }

        Text(l10n.string(.languageSelectHint))
          .font(Font.theme.meta)
          .foregroundStyle(Color.theme.textMuted)
      }
      .padding(Theme.Space.phrase)
      .frame(width: 440, alignment: .leading)
    }
  }
}

struct LanguageSelectOverlay: View {
  @Bindable var model: LanguageSelectModel
  @FocusState private var focused: Bool

  var body: some View {
    ZStack {
      Scrim(strength: .strong)
        .contentShape(Rectangle())
      LanguageSelectCard(model: model)
    }
    .ignoresSafeArea()
    .focusable()
    .focusEffectDisabled()
    .focused($focused)
    .onKeyPress { press in
      switch press.key {
      case .upArrow: model.move(-1); return .handled
      case .downArrow: model.move(1); return .handled
      default: return .ignored
      }
    }
    .onKeyPress(.return) {
      model.activate(); return .handled
    }
    .onChange(of: model.focusToken, initial: true) { focused = true }
  }
}
