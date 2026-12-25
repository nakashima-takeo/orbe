import Markdown
import SwiftUI

struct MarkdownInlineStyle {
  var inlineCodeFont: Font = Font.theme.code
  var inlineCodeBackground: Color = Color.theme.bgSunken
}

enum MarkdownInline {
  static func attributed(
    of container: Markup, style: MarkdownInlineStyle = MarkdownInlineStyle()
  ) -> AttributedString {
    var result = AttributedString()
    for child in container.children { result += render(child, style: style) }
    return result
  }

  private static func render(_ markup: Markup, style: MarkdownInlineStyle) -> AttributedString {
    switch markup {
    case let text as Markdown.Text:
      return AttributedString(text.string)
    case let code as InlineCode:
      var s = AttributedString(code.code)
      s.font = style.inlineCodeFont
      s.backgroundColor = style.inlineCodeBackground
      return s
    case let emphasis as Emphasis:
      return apply(attributed(of: emphasis, style: style), intent: .emphasized)
    case let strong as Strong:
      return apply(attributed(of: strong, style: style), intent: .stronglyEmphasized)
    case let strike as Strikethrough:
      var s = attributed(of: strike, style: style)
      for run in s.runs { s[run.range].strikethroughStyle = .single }
      return s
    case let link as Markdown.Link:
      var s = attributed(of: link, style: style)
      for run in s.runs {
        s[run.range].foregroundColor = Color.theme.accentPrimary
        s[run.range].underlineStyle = .single
      }
      return s
    case is SoftBreak:
      return AttributedString(" ")
    case is LineBreak:
      return AttributedString("\n")
    default:
      return AttributedString((markup as? InlineMarkup)?.plainText ?? markup.format())
    }
  }

  private static func apply(_ attributed: AttributedString, intent: InlinePresentationIntent)
    -> AttributedString
  {
    var s = attributed
    for run in s.runs {
      let existing = s[run.range].inlinePresentationIntent ?? []
      s[run.range].inlinePresentationIntent = existing.union(intent)
    }
    return s
  }
}
