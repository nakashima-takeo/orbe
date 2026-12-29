import SwiftUI

struct EditorItemButton<Label: View>: View {
  let isOpen: Bool
  var isEnabled = true
  let help: String
  let action: () -> Void
  @ViewBuilder let label: () -> Label

  var body: some View {
    HStack(spacing: Theme.Layout.editorItemButtonGap) {
      label()
      EditorGlyphView(
        glyph: EditorGlyphs.chevronDown, size: Theme.Layout.editorItemButtonCaret,
        color: Color.theme.editorMuted)
    }
    .lineLimit(1)
    .padding(.horizontal, Theme.Layout.editorItemButtonPadX)
    .frame(height: Theme.Layout.editorItemButton)
    .background(
      RoundedRectangle(cornerRadius: Theme.Layout.editorItemButtonRadius)
        .fill(
          Color.theme.surfaceInk.opacity(
            isOpen ? Theme.Opacity.editorItemButtonOpen : Theme.Opacity.editorItemButtonFill))
    )
    .overlay(
      RoundedRectangle(cornerRadius: Theme.Layout.editorItemButtonRadius)
        .strokeBorder(
          Color.theme.surfaceInk.opacity(Theme.Opacity.editorItemButtonBorder),
          lineWidth: Theme.Stroke.hairline)
    )
    .opacity(isEnabled ? 1 : Theme.Opacity.disabled)
    .contentShape(Rectangle())
    .onTapGesture(perform: action)
    .disabled(!isEnabled)
    .help(help)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(help)
    .accessibilityAddTraits(.isButton)
  }
}

struct EditorCurrentFileLabel: View {
  let file: EditorShellModel.CurrentFile

  var body: some View {
    ViewThatFits(in: .horizontal) {
      if !file.directory.isEmpty {
        HStack(spacing: Theme.Layout.editorItemButtonGap) {
          FileIconView(name: file.name)
          Text(file.directory)
            .font(Font.theme.editorItemButtonPath)
            .foregroundStyle(Color.theme.editorMuted)
            .fixedSize()
          name(file.name).fixedSize(horizontal: true, vertical: false)
          dot
        }
      }
      HStack(spacing: Theme.Layout.editorItemButtonGap) {
        FileIconView(name: file.name)
        EditorReadableName(file.name) { name($0) }
        dot
      }
    }
  }

  private func name(_ text: String) -> some View {
    Text(text)
      .font(Font.theme.editorItemButtonName)
      .italic(file.isPreview)
      .foregroundStyle(Color.theme.textPrimary)
  }

  @ViewBuilder private var dot: some View {
    if let dot = EditorMarkDot(file.mark, size: Theme.Layout.editorItemDot) { dot }
  }
}

enum EditorNameTruncation {
  case middle
  case tail
}

struct EditorReadableName<Content: View>: View {
  let text: String
  let prefixLength: Int
  let truncation: EditorNameTruncation
  let render: (String) -> Content

  init(
    _ text: String, prefixLength: Int = 1, truncation: EditorNameTruncation = .middle,
    @ViewBuilder render: @escaping (String) -> Content
  ) {
    self.text = text
    self.prefixLength = prefixLength
    self.truncation = truncation
    self.render = render
  }

  var body: some View {
    ViewThatFits(in: .horizontal) {
      EditorTruncatedName {
        render(text).lineLimit(1).truncationMode(truncation == .middle ? .middle : .tail)
        render(sample).lineLimit(1).fixedSize().hidden()
      }
      render(readableFloor).lineLimit(1).fixedSize()
    }
  }

  private var sample: String {
    switch truncation {
    case .middle: String(text.prefix(prefixLength)) + "…" + String(text.suffix(prefixLength))
    case .tail: readableFloor
    }
  }

  private var readableFloor: String {
    text.count > prefixLength + 1 ? String(text.prefix(prefixLength)) + "…" : text
  }
}

private struct EditorTruncatedName: Layout {
  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    guard let content = subviews.first else { return .zero }
    guard proposal.width == nil, subviews.count == 2 else { return content.sizeThatFits(proposal) }
    let full = content.sizeThatFits(proposal)
    return CGSize(
      width: min(full.width, subviews[1].sizeThatFits(.unspecified).width), height: full.height)
  }

  func placeSubviews(
    in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
  ) {
    for subview in subviews {
      subview.place(
        at: CGPoint(x: bounds.minX, y: bounds.midY), anchor: .leading,
        proposal: ProposedViewSize(width: proposal.width ?? bounds.width, height: bounds.height))
    }
  }
}

struct EditorMarkDot: View {
  private let isDiskChanged: Bool
  private let size: CGFloat
  @Environment(\.localization) private var l10n

  init?(_ mark: EditorItemListRow.Mark, size: CGFloat) {
    switch mark {
    case .unsaved: isDiskChanged = false
    case .diskChanged: isDiskChanged = true
    case .none, .close: return nil
    }
    self.size = size
  }

  var body: some View {
    let label = l10n.string(isDiskChanged ? .editorItemDiskChanged : .editorItemUnsaved)
    Circle().fill(isDiskChanged ? Color.theme.editorCaution : Color.theme.textPrimary)
      .frame(width: size, height: size)
      .help(label)
      .accessibilityLabel(label)
  }
}

struct EditorCurrentDiffLabel: View {
  let header: DiffFileHeader

  var body: some View {
    HStack(spacing: Theme.Layout.editorItemButtonGap) {
      if let badge = header.badge {
        Text(badge.label)
          .font(Font.theme.editorDiffHeaderBadge)
          .foregroundStyle(badge.color)
          .frame(width: Theme.Layout.editorDiffHeaderBadge)
      }
      EditorReadableName(header.name) { name in
        Text(name)
          .font(Font.theme.editorItemButtonName)
          .foregroundStyle(Color.theme.textPrimary)
      }
    }
  }
}

struct EditorCurrentCommitDiffLabel: View {
  let shortSha: String
  let name: String

  var body: some View {
    HStack(spacing: Theme.Layout.editorItemButtonGap) {
      Text(shortSha)
        .font(Font.theme.editorItemButtonPath)
        .foregroundStyle(Color.theme.editorMuted)
        .fixedSize()
      EditorReadableName(name) { fileName in
        Text(fileName)
          .font(Font.theme.editorItemButtonName)
          .foregroundStyle(Color.theme.textPrimary)
      }
    }
  }
}

struct EditorTag: View {
  let text: String

  var body: some View {
    Text(text)
      .font(Font.theme.editorTag)
      .foregroundStyle(Color.theme.textSecondary)
      .lineLimit(1)
      .fixedSize()
      .padding(.horizontal, Theme.Layout.editorTagPadX)
      .padding(.vertical, Theme.Layout.editorTagPadY)
      .overlay(
        RoundedRectangle(cornerRadius: Theme.Layout.editorTagRadius)
          .strokeBorder(
            Color.theme.surfaceInk.opacity(Theme.Opacity.editorTag),
            lineWidth: Theme.Stroke.hairline)
      )
  }
}
