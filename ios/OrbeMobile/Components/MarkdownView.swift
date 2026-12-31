import SwiftUI

struct MarkdownView: View {
  enum Style {
    case response, plan
  }

  let source: String
  let style: Style

  var body: some View {
    let blocks = MarkdownBlock.parse(source)
    VStack(alignment: .leading, spacing: 0) {
      ForEach(blocks.indices, id: \.self) { index in
        MarkdownBlockView(block: blocks[index], style: style, isLead: isLead(index, in: blocks))
          .padding(.top, index == 0 ? 0 : style.spacing(blocks[index - 1].kind, blocks[index].kind))
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private func isLead(_ index: Int, in blocks: [MarkdownBlock]) -> Bool {
    style == .plan && index == 1 && blocks[0].kind == .heading(level: 1)
      && blocks[1].kind == .paragraph
  }
}

extension MarkdownView.Style {
  fileprivate var size: CGFloat { self == .response ? 16 : 15 }

  fileprivate var line: CGFloat { self == .response ? 26 : 24 }

  fileprivate func spacing(_ previous: MarkdownBlock.Kind, _ next: MarkdownBlock.Kind) -> CGFloat {
    switch (previous, next) {
    case (_, .heading): 18
    case (.item, .item) where self == .plan: 6
    default: 10
    }
  }
}

private struct MarkdownBlockView: View {
  let block: MarkdownBlock
  let style: MarkdownView.Style
  let isLead: Bool

  var body: some View {
    switch block.kind {
    case .heading(let level):
      Text(block.text)
        .textStyle(
          style.size + (level == 1 ? 2 : 0), line: style.line + (level == 1 ? 1 : 0),
          weight: .semibold
        )
        .accessibilityAddTraits(.isHeader)
    case .paragraph:
      Text(block.text)
        .textStyle(style.size, line: style.line)
        .foregroundStyle(isLead ? Palette.textSecondary : Palette.text)
    case .code:
      MonoBox { Text(block.text) }
    case .item(let marker, let depth):
      HStack(alignment: .firstTextBaseline, spacing: style == .plan ? 4 : 10) {
        Text(marker?.text ?? "")
          .textStyle(style.size, line: style.line)
          .foregroundStyle(style == .plan ? Palette.text : Palette.textMuted)
          .frame(minWidth: style == .plan ? 18 : 7, alignment: .trailing)
        Text(block.text)
          .textStyle(style.size, line: style.line)
      }
      .padding(.leading, CGFloat(depth - 1) * 18)
    }
  }
}

extension MarkdownBlock.Marker {
  fileprivate var text: String {
    switch self {
    case .bullet: "•"
    case .number(let number): "\(number)."
    }
  }
}
