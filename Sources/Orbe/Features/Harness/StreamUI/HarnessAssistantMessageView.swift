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

  var body: some View {
    let responseCopy =
      blocks.isEmpty
      ? nil
      : copySource.map {
        HarnessResponseCopy(markdown: $0, feedback: feedback)
      }
    let markdown = HarnessMarkdownView(
      blocks: blocks,
      highlightStore: highlightStore,
      showsStreamingCaret: showsStreamingCaret,
      isStaticPreview: isStaticPreview
    )
    .environment(\.harnessResponseCopy, responseCopy)

    if let responseCopy {
      let copyOverhang = textMetrics.length(Theme.Layout.harnessAssistantCopyOverhang)
      markdown
        .padding(.bottom, copyOverhang)
        .overlay(alignment: .bottomTrailing) {
          let isVisible = isHovering || feedback.isCopied
          HarnessCopyButton(
            style: .floatingIcon, isCopied: feedback.isCopied, onCopy: responseCopy.perform
          )
          .opacity(isVisible ? 1 : 0)
          .allowsHitTesting(isVisible)
          .accessibilityHidden(false)
        }
        .padding(.horizontal, Theme.Layout.harnessStreamBodyInset)
        .contentShape(Rectangle())
        .onHover { isHovering = $0 }
        .padding(.bottom, -copyOverhang)
        .onDisappear {
          feedback.reset()
          isHovering = false
        }
    } else {
      markdown
        .padding(.horizontal, Theme.Layout.harnessStreamBodyInset)
    }
  }
}
