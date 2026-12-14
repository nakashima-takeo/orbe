import AppKit

/// ハーネス単一ストリーム向けの共有 Markdown 変換プリセット（`PrCommentMarkdown` 変換層のみ共用）。
extension PrCommentMarkdown.Style {
  static let harnessStream = PrCommentMarkdown.Style(
    bodyFont: Theme.Typography.harnessAssistantBody,
    strongFont: Theme.Typography.harnessAssistantBodyStrong,
    codeFont: Theme.Typography.harnessAssistantCode,
    textColor: Theme.Color.textPrimary,
    quotedTextColor: Theme.Color.textMuted,
    linkColor: Theme.Color.accentBright,
    codeTextColor: Theme.Color.textPrimary,
    inlineCodeTextColor: Theme.Color.textSecondary,
    inlineCodePadding: 0,
    listIndent: Theme.Layout.harnessMarkdownListIndent,
    listMarkerGap: Theme.Layout.harnessMarkdownListMarkerGap,
    quoteBarWidth: Theme.Layout.harnessMarkdownQuoteBar,
    quoteGap: Theme.Layout.harnessMarkdownQuoteGap,
    parseSuggestions: false,
    parseFootnotes: false
  )
}
