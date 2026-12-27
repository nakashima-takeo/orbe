import SwiftUI

struct HarnessAssistantMessageView: View {
  let blocks: [HarnessMarkdownBlock]
  let copySource: String?
  let highlightStore: HarnessCodeHighlightStore
  let showsStreamingCaret: Bool
  let isStaticPreview: Bool

  @Environment(\.harnessTextMetrics) private var textMetrics
  @State private var feedback = HarnessCopyFeedback()
  @State private var isHovering = false
  @State private var isHoveringCopy = false

  var body: some View {
    let responseCopy =
      blocks.isEmpty
      ? nil
      : copySource.map {
        HarnessResponseCopy(markdown: $0, feedback: feedback)
      }
    HarnessMarkdownView(
      blocks: blocks,
      highlightStore: highlightStore,
      showsStreamingCaret: showsStreamingCaret,
      isStaticPreview: isStaticPreview
    )
    .environment(\.harnessResponseCopy, responseCopy)
    .padding(.horizontal, Theme.Layout.harnessStreamBodyInset)
    .contentShape(Rectangle())
    .onHover { isHovering = $0 }
    .overlay(alignment: .bottomTrailing) {
      if let responseCopy {
        let isVisible = isHovering || isHoveringCopy || feedback.isCopied
        HarnessCopyButton(
          style: .floatingIcon, isCopied: feedback.isCopied, onCopy: responseCopy.perform
        )
        .onHover { isHoveringCopy = $0 }
        .opacity(isVisible ? 1 : 0)
        .allowsHitTesting(isVisible)
        .accessibilityHidden(false)
        .padding(.trailing, Theme.Layout.harnessStreamBodyInset)
        .offset(y: textMetrics.length(Theme.Layout.harnessStreamRowLead))
      }
    }
    .onDisappear {
      feedback.reset()
      isHovering = false
      isHoveringCopy = false
    }
  }
}
