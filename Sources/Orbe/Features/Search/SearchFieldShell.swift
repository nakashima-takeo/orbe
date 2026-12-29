import SwiftUI

struct SearchFieldShell<Field: View>: View {
  let model: SearchBarModel
  let translucency: ChromeTranslucency
  let localization: LocalizationStore
  @ViewBuilder let field: () -> Field

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: Theme.Space.step) {
      field()
        .frame(maxWidth: .infinity)
      if let countText = model.countText(localization) {
        Text(countText)
          .font(Font.theme.captionDigit)
          .foregroundStyle(model.countIsNoMatch ? Color.theme.danger : Color.theme.textMuted)
          .fixedSize()
      }
    }
    .frame(width: SearchField.fieldWidth)
    .padding(.horizontal, Theme.Space.step)
    .padding(.vertical, Theme.Space.step)
    .background {
      ZStack {
        if !translucency.translucent || translucency.blur {
          VisualEffectView(material: .menu)
        }
        Color(nsColor: Theme.Glass.surface(.popup)).opacity(translucency.effectiveOpacity)
      }
    }
    .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.md))
    .overlay(
      RoundedRectangle(cornerRadius: Theme.Radius.md)
        .strokeBorder(
          Color(nsColor: Theme.Glass.border(.popup)), lineWidth: Theme.Stroke.hairline)
    )
    .overlay(
      RoundedRectangle(cornerRadius: Theme.Radius.md)
        .strokeBorder(
          Color.theme.accentFocus, lineWidth: model.typing ? Theme.Stroke.focusRing : 0)
    )
  }
}
