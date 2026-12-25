import SwiftUI

struct HarnessAssistantMessageView: View {
  let blocks: [HarnessMarkdownBlock]
  let copySource: String?
  let highlightStore: HarnessCodeHighlightStore
  let showsStreamingCaret: Bool
  let isStaticPreview: Bool

  @State private var feedback = HarnessCopyFeedback()
  @State private var isHovering = false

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
    .padding(.vertical, Theme.Layout.harnessAssistantGapY)
    .overlay(alignment: .bottomTrailing) {
      if let responseCopy {
        let isVisible = isHovering || feedback.isCopied
        HarnessCopyButton(
          style: .floatingIcon, isCopied: feedback.isCopied, onCopy: responseCopy.perform
        )
        .opacity(isVisible ? 1 : 0)
        .allowsHitTesting(isVisible)
        .accessibilityHidden(false)
      }
    }
    .padding(.horizontal, Theme.Layout.harnessStreamBodyInset)
    .contentShape(Rectangle())
    .onHover { isHovering = $0 }
    .onDisappear {
      feedback.reset()
      isHovering = false
    }
  }
}
