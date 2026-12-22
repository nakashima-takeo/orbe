import SwiftUI

/// リンクを持たない、読み取り専用で選択可能なテキストビュー（コードブロックと diff 本文で共用）。
struct HarnessSelectableText: View {
  let config: HarnessSelectableTextView.ContentConfiguration
  var isCaretVisible = false

  var body: some View {
    HarnessSearchHighlightReader { highlight in
      HarnessSelectableTextRepresentable(
        config: config, isCaretVisible: isCaretVisible, searchHighlight: highlight)
    }
  }
}

private struct HarnessSelectableTextRepresentable: NSViewRepresentable {
  let config: HarnessSelectableTextView.ContentConfiguration
  let isCaretVisible: Bool
  let searchHighlight: HarnessSearchHighlight?

  func makeNSView(context: Context) -> HarnessSelectableTextView {
    let view = HarnessSelectableTextView()
    apply(to: view, context: context)
    return view
  }

  func updateNSView(_ nsView: HarnessSelectableTextView, context: Context) {
    apply(to: nsView, context: context)
  }

  func sizeThatFits(
    _ proposal: ProposedViewSize, nsView: HarnessSelectableTextView, context: Context
  ) -> CGSize? {
    nsView.fittingSize(for: proposal)
  }

  private func apply(to view: HarnessSelectableTextView, context: Context) {
    view.applyMenuContext(from: context.environment)
    view.applyContentIfNeeded(config)
    view.applySearchHighlight(searchHighlight)
    context.environment.harnessSearchScope?.report(view, highlight: searchHighlight)
    view.setCaretVisible(isCaretVisible)
  }
}
