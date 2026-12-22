import AppKit
import OrbeEditorCore
import SwiftUI

/// ハーネス Assistant 本文のコードブロックビュー。
/// 局所 `@State` と非観測キャッシュで各ブロック独立に非同期構文彩色し、ストリーミング中の明滅を防ぐ。
struct HarnessMarkdownCodeBlockView: View {
  private static let streamingThrottle: Duration = .milliseconds(150)

  let language: String?
  let code: String
  let highlightStore: HarnessCodeHighlightStore
  let isStreamingTail: Bool
  let isStaticPreview: Bool
  var caret: HarnessStreamingCaret?

  @State private var viewportWidth: CGFloat = 0
  @State private var isHoveringCard = false
  @State private var isCopied = false
  @State private var copyResetTask: Task<Void, Never>?
  @State private var resolved: ResolvedSpans?
  @State private var lastStreamingHighlightAt: ContinuousClock.Instant?

  struct ResolvedSpans: Equatable {
    let language: String
    let code: String
    let spans: [HighlightSpan]

    static func == (lhs: Self, rhs: Self) -> Bool {
      lhs.language.utf8.elementsEqual(rhs.language.utf8)
        && lhs.code.utf8.elementsEqual(rhs.code.utf8)
        && lhs.spans == rhs.spans
    }

    func spansForDisplay(language: String, code: String) -> [HighlightSpan]? {
      guard self.language.utf8.elementsEqual(language.utf8) else { return nil }
      if self.code.utf8.elementsEqual(code.utf8) {
        return spans
      }
      if !self.code.isEmpty, code.utf8.starts(with: self.code.utf8) {
        return spans
      }
      return nil
    }
  }

  struct HighlightTaskKey: Hashable {
    let language: String?
    let code: String
    let isStreamingTail: Bool
    let isStaticPreview: Bool

    static func == (lhs: Self, rhs: Self) -> Bool {
      let languageMatches: Bool
      switch (lhs.language, rhs.language) {
      case (nil, nil):
        languageMatches = true
      case (let lhsLang?, let rhsLang?):
        languageMatches = lhsLang.utf8.elementsEqual(rhsLang.utf8)
      default:
        languageMatches = false
      }
      return languageMatches
        && lhs.code.utf8.elementsEqual(rhs.code.utf8)
        && lhs.isStreamingTail == rhs.isStreamingTail
        && lhs.isStaticPreview == rhs.isStaticPreview
    }

    func hash(into hasher: inout Hasher) {
      if let language {
        hasher.combine(true)
        Self.combineUTF8(language, into: &hasher)
      } else {
        hasher.combine(false)
      }
      Self.combineUTF8(code, into: &hasher)
      hasher.combine(isStreamingTail)
      hasher.combine(isStaticPreview)
    }

    private static func combineUTF8(_ text: String, into hasher: inout Hasher) {
      let utf8 = text.utf8
      hasher.combine(utf8.count)
      let didHash =
        utf8.withContiguousStorageIfAvailable { buffer -> Bool in
          hasher.combine(bytes: UnsafeRawBufferPointer(buffer))
          return true
        } ?? false
      if !didHash {
        Array(utf8).withUnsafeBytes { hasher.combine(bytes: $0) }
      }
    }
  }

  private var effectiveViewportWidth: CGFloat {
    viewportWidth > 0 ? viewportWidth : Theme.Layout.harnessMdFallbackViewportWidth
  }

  private var activeSpans: [HighlightSpan] {
    guard let language, code.utf8.count <= LanguageRegistry.defaultHighlightMaxBytes else {
      return []
    }
    if isStaticPreview {
      return highlightStore.highlightSync(language: language, code: code)
    }
    if !isStreamingTail, let cached = highlightStore.cachedSpans(language: language, code: code) {
      return cached
    }
    if let local = resolved?.spansForDisplay(language: language, code: code) {
      return local
    }
    return highlightStore.streamingFallbackSpans(language: language, code: code) ?? []
  }

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: Theme.Layout.harnessMdCodeBlockRadius)
    VStack(alignment: .leading, spacing: 0) {
      if let language {
        headerBar(language: language)
      }
      codeBodyView
    }
    .background(Color.theme.harnessMdCodeBlockBg)
    .clipShape(shape)
    .overlay {
      shape.strokeBorder(
        Color.theme.harnessMdCodeBlockBorder, lineWidth: Theme.Stroke.hairline)
    }
    .overlay(alignment: .topTrailing) {
      if language == nil {
        let isVisible = isHoveringCard || isCopied
        floatingCopyButton
          .opacity(isVisible ? 1 : 0)
          .allowsHitTesting(isVisible)
          // 不透明度 0 の要素は SwiftUI が AX から外すため、VoiceOver から常時実行できるよう明示的に戻す。
          .accessibilityHidden(false)
          .padding(.top, Theme.Layout.harnessMdCopyFloatingInset)
          .padding(.trailing, Theme.Layout.harnessMdCopyFloatingInset)
      }
    }
    .onHover { isHoveringCard = $0 }
    .onGeometryChange(for: CGFloat.self) {
      $0.size.width
    } action: {
      viewportWidth = $0
    }
    .task(
      id: HighlightTaskKey(
        language: language, code: code, isStreamingTail: isStreamingTail,
        isStaticPreview: isStaticPreview)
    ) {
      await runHighlightTask()
    }
    .onChange(of: code) { _, _ in
      resetCopyFeedback()
    }
    .onDisappear {
      resetCopyFeedback()
    }
  }

  private func headerBar(language: String) -> some View {
    HStack(spacing: Theme.Space.step) {
      Text(verbatim: language)
        .font(Font.theme.harnessMdCodeHeader)
        .foregroundStyle(Color.theme.harnessTextSubtle)
        .lineLimit(1)
        .truncationMode(.tail)
      Spacer(minLength: Theme.Space.step)
      HarnessCodeCopyButton(isCopied: isCopied, isFloating: false, onCopy: copyCode)
    }
    .frame(height: Theme.Layout.harnessMdCodeHeaderHeight)
    .padding(.leading, Theme.Layout.harnessMdCodeHeaderPadLeading)
    .padding(.trailing, Theme.Layout.harnessMdCodeHeaderPadTrailing)
    .background(Color.theme.harnessMdCodeHeaderBg)
    .overlay(alignment: .bottom) {
      Rectangle()
        .fill(Color.theme.surface1)
        .frame(height: Theme.Stroke.hairline)
    }
  }

  private var floatingCopyButton: some View {
    HarnessCodeCopyButton(isCopied: isCopied, isFloating: true, onCopy: copyCode)
  }

  private var codeBodyView: some View {
    let font = Theme.Typography.harnessMdCode
    let targetLineHeight = font.pointSize * Theme.Typography.harnessMdCodeLineHeight
    let padX = Theme.Layout.harnessMdCodePadX
    let padY = Theme.Layout.harnessMdCodePadY
    return ScrollView(.horizontal) {
      Group {
        if code.isEmpty {
          if let caret {
            HarnessStreamingCaretBar(caret: caret)
              .frame(height: targetLineHeight, alignment: .center)
          } else {
            Color.clear.frame(height: targetLineHeight)
          }
        } else {
          let attributed = Self.attributedCode(code, spans: activeSpans)
          let config = HarnessSelectableTextView.ContentConfiguration(
            attributedString: attributed,
            baseFont: font,
            lineHeight: targetLineHeight,
            wrapMode: .unwrapped,
            bleed: .zero,
            showsCaret: caret != nil,
            endsWithCodeChip: false
          )
          if let caret {
            HarnessStreamingCaretTimeline(caret: caret) { visible in
              HarnessCodeBlockTextRepresentable(config: config, isCaretVisible: visible)
            }
          } else {
            HarnessCodeBlockTextRepresentable(config: config, isCaretVisible: false)
          }
        }
      }
      .padding(.horizontal, padX)
      .padding(.vertical, padY)
      .frame(minWidth: effectiveViewportWidth, alignment: .leading)
    }
    .scrollIndicators(.automatic)
  }

  private func runHighlightTask() async {
    guard !isStaticPreview, let language, !code.isEmpty,
      code.utf8.count <= LanguageRegistry.defaultHighlightMaxBytes
    else { return }
    if !isStreamingTail {
      if let cached = highlightStore.cachedSpans(language: language, code: code) {
        resolved = ResolvedSpans(language: language, code: code, spans: cached)
        return
      }
      let spans = await highlightStore.highlightCommitted(language: language, code: code)
      guard !Task.isCancelled else { return }
      resolved = ResolvedSpans(language: language, code: code, spans: spans)
      return
    }

    if let last = lastStreamingHighlightAt {
      let elapsed = last.duration(to: .now)
      let throttle = Self.streamingThrottle
      if elapsed < throttle {
        try? await Task.sleep(for: throttle - elapsed)
      }
    }
    guard !Task.isCancelled else { return }
    let spans = await highlightStore.highlightStreaming(language: language, code: code)
    guard !Task.isCancelled else { return }
    lastStreamingHighlightAt = .now
    resolved = ResolvedSpans(language: language, code: code, spans: spans)
  }

  private func copyCode() {
    AppPasteboard.copy(code)
    copyResetTask?.cancel()
    isCopied = true
    copyResetTask = Task { @MainActor in
      try? await Task.sleep(for: .milliseconds(1_500))
      guard !Task.isCancelled else { return }
      isCopied = false
      copyResetTask = nil
    }
  }

  private func resetCopyFeedback() {
    copyResetTask?.cancel()
    copyResetTask = nil
    if isCopied { isCopied = false }
  }

  /// UTF-16 オフセットの `[HighlightSpan]` を単一走査で `NSAttributedString` へ適用する。
  static func attributedCode(_ code: String, spans: [HighlightSpan]) -> NSAttributedString {
    let font = Theme.Typography.harnessMdCode
    let targetLineHeight = font.pointSize * Theme.Typography.harnessMdCodeLineHeight
    let paragraph = NSMutableParagraphStyle()
    paragraph.minimumLineHeight = targetLineHeight
    paragraph.maximumLineHeight = targetLineHeight
    paragraph.lineBreakMode = .byClipping
    let baseAttributes: [NSAttributedString.Key: Any] = [
      .font: font,
      .foregroundColor: Theme.Color.textPrimary,
      .paragraphStyle: paragraph,
    ]
    let result = NSMutableAttributedString(string: code, attributes: baseAttributes)
    guard !spans.isEmpty else { return result }
    let totalLength = (code as NSString).length
    let roleColors = Theme.Color.syntaxRoleColors
    var utf16Offset = 0
    for span in spans {
      let start = span.range.location
      let end = NSMaxRange(span.range)
      guard start >= utf16Offset, start < end, end <= totalLength,
        let color = roleColors[span.role]
      else { continue }
      utf16Offset = end
      result.addAttribute(.foregroundColor, value: color, range: span.range)
    }
    return result
  }
}

private struct HarnessCodeBlockTextRepresentable: NSViewRepresentable {
  let config: HarnessSelectableTextView.ContentConfiguration
  let isCaretVisible: Bool

  func makeNSView(context: Context) -> HarnessSelectableTextView {
    let view = HarnessSelectableTextView()
    view.applyContentIfNeeded(config)
    view.setCaretVisible(isCaretVisible)
    return view
  }

  func updateNSView(_ nsView: HarnessSelectableTextView, context: Context) {
    nsView.applyContentIfNeeded(config)
    nsView.setCaretVisible(isCaretVisible)
  }

  func sizeThatFits(
    _ proposal: ProposedViewSize, nsView: HarnessSelectableTextView, context: Context
  ) -> CGSize? {
    nsView.fittingSize(for: proposal)
  }
}

private struct HarnessCodeCopyButton: View {
  let isCopied: Bool
  let isFloating: Bool
  let onCopy: () -> Void

  @Environment(\.localization) private var localization
  @State private var isHovering = false

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: Theme.Layout.harnessMdCopyButtonRadius)
    let foreground: Color =
      isCopied
      ? Color.theme.success
      : (isHovering ? Color.theme.textPrimary : Color.theme.textMuted)
    let label = localization.string(isCopied ? .harnessMarkdownCopied : .harnessMarkdownCopy)
    return Button(action: onCopy) {
      HStack(spacing: Theme.Layout.harnessMdCopyButtonGap) {
        MarkGlyph(
          kind: isCopied ? .success : .copy,
          width: Theme.Layout.harnessMdCopyGlyphSize,
          color: foreground
        )
        Text(verbatim: label)
          .font(Font.theme.harnessMdCopyButton)
          .foregroundStyle(foreground)
      }
      .padding(.horizontal, Theme.Layout.harnessMdCopyButtonPadX)
      .padding(.vertical, Theme.Layout.harnessMdCopyButtonPadY)
      .background {
        if isFloating {
          shape.fill(Color.theme.bgBase)
            .overlay {
              if isHovering {
                shape.fill(Color.theme.surfaceInk.opacity(Theme.Opacity.harnessGhostHover))
              }
            }
        } else if isHovering {
          shape.fill(Color.theme.surfaceInk.opacity(Theme.Opacity.harnessGhostHover))
        }
      }
      .overlay {
        if isFloating {
          shape.strokeBorder(Color.theme.surface1, lineWidth: Theme.Stroke.hairline)
        }
      }
      .contentShape(shape)
    }
    .buttonStyle(.plain)
    .onHover { isHovering = $0 }
    .accessibilityLabel(label)
  }
}
