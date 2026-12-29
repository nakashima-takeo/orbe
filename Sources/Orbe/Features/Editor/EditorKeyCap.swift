import SwiftUI

struct EditorKeyCap: View {
  enum Content {
    case text(String)
    case glyph(EditorGlyphs.Glyph)
  }

  let content: Content
  var foreground = Color.theme.textSecondary
  var ground = Color.theme.surfaceInk.opacity(Theme.Opacity.editorKeyCap)

  var body: some View {
    label
      .padding(.horizontal, Theme.Layout.editorKeyCapPadX)
      .frame(minWidth: Theme.Layout.editorKeyCap, minHeight: Theme.Layout.editorKeyCap)
      .background(RoundedRectangle(cornerRadius: Theme.Layout.editorKeyCapRadius).fill(ground))
  }

  @ViewBuilder private var label: some View {
    switch content {
    case .text(let text):
      Text(text)
        .font(Font.theme.editorKeyCap)
        .foregroundStyle(foreground)
    case .glyph(let glyph):
      EditorGlyphView(glyph: glyph, size: Theme.Layout.editorKeyCapGlyph, color: foreground)
    }
  }
}
