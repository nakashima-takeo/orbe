import AppKit
import SwiftUI

@Observable final class ChromeFontResolver {
  var emojiFont: NSFont? = TitleGlyphs.notoEmoji

  var tabTitleFont: NSFont = Theme.Typography.chrome

  func attributed(_ text: String, base: NSFont) -> AttributedString {
    TitleGlyphs.attributed(text, base: base, emoji: emojiFont)
  }

  func width(_ text: String, base: NSFont) -> CGFloat {
    TitleGlyphs.width(text, base: base, emoji: emojiFont)
  }

  func text(_ text: String, base: NSFont) -> Text {
    TitleGlyphs.needsAssignment(text)
      ? Text(attributed(text, base: base)) : Text(verbatim: text)
  }
}

private struct ChromeFontResolverKey: EnvironmentKey {
  static let defaultValue = ChromeFontResolver()
}

extension EnvironmentValues {
  var chromeFontResolver: ChromeFontResolver {
    get { self[ChromeFontResolverKey.self] }
    set { self[ChromeFontResolverKey.self] = newValue }
  }
}
