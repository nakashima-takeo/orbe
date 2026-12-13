import AppKit
import SwiftUI

/// ハーネス単一ストリーム向けの共有 Markdown プリセット（変換層・描画層の 2 層分離）。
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
    inlineCodePadding: Theme.Layout.harnessMarkdownInlineCodePad,
    listIndent: Theme.Layout.harnessMarkdownListIndent,
    listMarkerGap: Theme.Layout.harnessMarkdownListMarkerGap,
    quoteBarWidth: Theme.Layout.harnessMarkdownQuoteBar,
    quoteGap: Theme.Layout.harnessMarkdownQuoteGap,
    parseSuggestions: false
  )
}

extension PrMarkdownView.Style {
  static var harnessStream: PrMarkdownView.Style {
    PrMarkdownView.Style(
      bodyFont: Theme.Typography.harnessAssistantBody,
      bodyLineHeight: Theme.Typography.harnessAssistantBodyLineHeight,
      blockGap: Theme.Layout.harnessMarkdownBlockGap,
      codePadding: Theme.Layout.harnessMarkdownCodePad,
      codeCornerRadius: Theme.Layout.harnessMarkdownCodeRadius,
      codeBackground: Color.theme.harnessCodeBg,
      inlineCodeBackground: Color.theme.harnessCodeBg,
      markerColor: Color.theme.textMuted,
      quoteBarColor: Color.theme.harnessLogGuide,
      quoteBarWidth: Theme.Layout.harnessMarkdownQuoteBar
    )
  }
}
