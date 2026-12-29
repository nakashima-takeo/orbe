import SwiftUI

extension WorkspaceCreateCard {
  struct SuggestionLayout {
    static let rowHeight: CGFloat = 29
    private static let listCap: CGFloat = 186
    let listMaxHeight: CGFloat
    let showsFooter: Bool

    init?(bodyMaxHeight: CGFloat, footerHeight: CGFloat) {
      guard bodyMaxHeight >= Self.rowHeight else { return nil }
      let fits = bodyMaxHeight >= Self.rowHeight + footerHeight
      showsFooter = footerHeight > 0 && fits
      listMaxHeight = fits ? min(Self.listCap, bodyMaxHeight - footerHeight) : bodyMaxHeight
    }
  }

  var suggestionLayout: SuggestionLayout? {
    guard !model.suggestions.isEmpty else { return nil }
    return SuggestionLayout(bodyMaxHeight: bodyMaxHeight, footerHeight: suggestionFooterHeight)
  }

  private struct SuggestionScrollState: Equatable {
    let index: Int
    let height: CGFloat
    let token: Int
  }

  func suggestionsDropdown(_ layout: SuggestionLayout, scrollToken: Int) -> some View {
    let selection = SuggestionScrollState(
      index: model.highlighted, height: layout.listMaxHeight, token: scrollToken)
    return GlassPanel(level: .popup) {
      VStack(alignment: .leading, spacing: 0) {
        ScrollViewReader { proxy in
          ScrollView {
            VStack(spacing: 0) {
              ForEach(Array(model.suggestions.enumerated()), id: \.element.id) { entry in
                suggestionRow(index: entry.offset, suggestion: entry.element).id(entry.offset)
              }
            }
          }
          .frame(maxHeight: layout.listMaxHeight)
          .fixedSize(horizontal: false, vertical: true)
          .clipped()
          .scrollIndicators(.automatic)
          .onChange(of: selection, initial: true) { proxy.scrollTo(selection.index) }
        }
        VStack(alignment: .leading, spacing: 0) {
          divider
          suggestionFooter
        }
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGFloat.self, of: \.size.height) { suggestionFooterHeight = $0 }
        .frame(height: layout.showsFooter ? nil : 0)
        .clipped()
        .accessibilityHidden(!layout.showsFooter)
      }
    }
  }

  private var suggestionFooter: some View {
    HStack(spacing: Theme.Space.beat) {
      Text(l10n.string(.wsHintMove))
      Text(l10n.string(.wsHintComplete))
      Spacer(minLength: Theme.Space.step)
      Text(
        l10n.plural(
          model.suggestions.count, one: .wsSuggestionCountOne, other: .wsSuggestionCountOther)
      )
      .foregroundStyle(Color.theme.textMuted)
    }
    .font(Font.theme.meta)
    .foregroundStyle(Color.theme.stateIdle)
    .padding(.horizontal, Theme.Space.beat)
    .padding(.vertical, Theme.Space.note)
  }

  private func suggestionRow(index: Int, suggestion: FolderSuggestion) -> some View {
    let selected = index == model.highlighted
    let nameColor = selected ? Color.theme.textPrimary : Color.theme.textSecondary
    return HStack(spacing: Theme.Space.step) {
      Text("▸")
        .font(Font.theme.workspaceName)
        .foregroundStyle(selected ? Color.theme.accentPrimary : Color.theme.stateIdle)
      (Text(suggestion.name).foregroundColor(nameColor)
        + Text("/").foregroundColor(Color.theme.stateIdle))
        .font(Font.theme.workspaceName)
        .lineLimit(1)
        .layoutPriority(1)
      Text((suggestion.fullPath as NSString).abbreviatingWithTildeInPath)
        .font(Font.theme.meta)
        .foregroundStyle(selected ? Color.theme.textMuted : Color.theme.stateIdle)
        .lineLimit(1)
        .truncationMode(.tail)
      Spacer(minLength: Theme.Space.tick)
      if suggestion.isRepo {
        Text("git")
          .font(Font.theme.meta)
          .foregroundStyle(Color.theme.stateDone)
      }
    }
    .padding(.horizontal, Theme.Space.beat)
    .frame(height: SuggestionLayout.rowHeight)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(selected ? Color.theme.selectionFill : Color.clear)
    .contentShape(Rectangle())
    .onTapGesture {
      model.highlighted = index
      model.acceptSuggestion()
    }
  }
}
