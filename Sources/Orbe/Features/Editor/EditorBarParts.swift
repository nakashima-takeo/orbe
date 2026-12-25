import SwiftUI

struct EditorBarSeparator: View {
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    Rectangle().fill(EditorInk(scheme).hairline(Theme.Opacity.editorBarSeparator))
      .frame(width: Theme.Stroke.hairline, height: Theme.Layout.editorBarSeparator)
      .padding(.horizontal, Theme.Space.note)
  }
}

struct EditorBarChip<Content: View>: View {
  enum Style {
    case plain
    case filled
  }

  var style = Style.plain
  var isEnabled = true
  let help: String
  var action: (() -> Void)?
  @ViewBuilder let content: () -> Content

  var body: some View {
    if let action {
      face
        .contentShape(Rectangle())
        .onTapGesture { if isEnabled { action() } }
        .help(help)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(help)
        .accessibilityAddTraits(.isButton)
    } else {
      face
        .help(help)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(help)
    }
  }

  private var face: some View {
    HStack(
      spacing: style == .filled
        ? Theme.Layout.editorBarChipFilledGap : Theme.Layout.editorBarChipGap
    ) {
      content()
    }
    .font(style == .filled ? Font.theme.editorBarChipFilled : Font.theme.editorBarChip)
    .foregroundStyle(Color.theme.textPrimary)
    .lineLimit(1)
    .padding(
      .horizontal,
      style == .filled ? Theme.Layout.editorBarChipFilledPadX : Theme.Layout.editorBarChipPadX
    )
    .frame(height: Theme.Layout.editorBarChip)
    .background(
      RoundedRectangle(cornerRadius: Theme.Layout.editorBarChipRadius)
        .fill(
          style == .filled
            ? Color.theme.surfaceInk.opacity(Theme.Opacity.editorBarChipFill) : .clear)
    )
    .opacity(isEnabled ? 1 : Theme.Opacity.disabled)
  }
}

struct EditorBarIconButton: View {
  let glyph: EditorGlyphs.Glyph
  var isPressed = false
  let help: String
  let action: () -> Void

  var body: some View {
    EditorGlyphView(
      glyph: glyph, size: Theme.Layout.editorBarIconGlyph,
      color: isPressed ? Color.theme.textPrimary : Color.theme.textSecondary
    )
    .frame(width: Theme.Layout.editorBarIconButton, height: Theme.Layout.editorBarIconButton)
    .background(
      RoundedRectangle(cornerRadius: Theme.Layout.editorBarIconButtonRadius)
        .fill(
          isPressed ? Color.theme.surfaceInk.opacity(Theme.Opacity.editorBarIconPressed) : .clear)
    )
    .contentShape(Rectangle())
    .onTapGesture(perform: action)
    .help(help)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(help)
    .accessibilityAddTraits(.isButton)
  }
}

struct EditorBarActionButton<Badge: View, Detail: View>: View {
  let title: String
  var isOpen = false
  var isEnabled = true
  let help: String
  var accessibilityName: String?
  let action: () -> Void
  @ViewBuilder let badge: () -> Badge
  @ViewBuilder let detail: () -> Detail
  @Environment(\.editorBarActionFrame) private var reportFrame
  @State private var frameID = UUID()

  var body: some View {
    ViewThatFits(in: .horizontal) {
      face(showsDetail: true)
      face(showsDetail: false)
    }
    .onGeometryChange(for: CGRect.self) {
      $0.frame(in: .named(EditorBarRoot.space))
    } action: {
      reportFrame(frameID, $0)
    }
    .onDisappear { reportFrame(frameID, nil) }
    .padding(.leading, Theme.Layout.editorBarActionLead)
    .editorBarPart(.trailing, grows: .actionDetail)
  }

  private func face(showsDetail: Bool) -> some View {
    HStack(spacing: Theme.Layout.editorBarActionGap) {
      Text(title)
        .font(Font.theme.editorBarAction)
        .foregroundStyle(Color.theme.textPrimary)
      if showsDetail { detail() }
      badge()
      EditorGlyphView(
        glyph: EditorGlyphs.chevronDown, size: Theme.Layout.editorItemButtonCaret,
        color: Color.theme.accentBright)
    }
    .lineLimit(1)
    .fixedSize()
    .padding(.leading, Theme.Layout.editorBarActionPadLeading)
    .padding(.trailing, Theme.Layout.editorBarActionPadTrailing)
    .frame(height: Theme.Layout.editorBarAction)
    .background(
      RoundedRectangle(cornerRadius: Theme.Layout.editorBarActionRadius)
        .fill(
          Color.theme.accentPrimary.opacity(
            isOpen ? Theme.Opacity.editorBarActionOpen : Theme.Opacity.editorBarActionFill))
    )
    .overlay(
      RoundedRectangle(cornerRadius: Theme.Layout.editorBarActionRadius)
        .strokeBorder(
          Color.theme.accentPrimary.opacity(Theme.Opacity.editorBarActionBorder),
          lineWidth: Theme.Stroke.hairline)
    )
    .opacity(isEnabled ? 1 : Theme.Opacity.disabled)
    .contentShape(Rectangle())
    .onTapGesture { if isEnabled { action() } }
    .help(help)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(accessibilityName ?? help)
    .accessibilityAddTraits(.isButton)
  }
}

extension EditorBarActionButton where Badge == EmptyView, Detail == EmptyView {
  init(
    title: String, isOpen: Bool = false, isEnabled: Bool = true, help: String,
    accessibilityName: String? = nil, action: @escaping () -> Void
  ) {
    self.init(
      title: title, isOpen: isOpen, isEnabled: isEnabled, help: help,
      accessibilityName: accessibilityName, action: action,
      badge: { EmptyView() }, detail: { EmptyView() })
  }
}

extension EditorBarActionButton where Badge == EmptyView {
  init(
    title: String, isOpen: Bool = false, isEnabled: Bool = true, help: String,
    accessibilityName: String? = nil, action: @escaping () -> Void,
    @ViewBuilder detail: @escaping () -> Detail
  ) {
    self.init(
      title: title, isOpen: isOpen, isEnabled: isEnabled, help: help,
      accessibilityName: accessibilityName, action: action,
      badge: { EmptyView() }, detail: detail)
  }
}

extension EditorBarActionButton where Detail == EmptyView {
  init(
    title: String, isOpen: Bool = false, isEnabled: Bool = true, help: String,
    accessibilityName: String? = nil, action: @escaping () -> Void,
    @ViewBuilder badge: @escaping () -> Badge
  ) {
    self.init(
      title: title, isOpen: isOpen, isEnabled: isEnabled, help: help,
      accessibilityName: accessibilityName, action: action,
      badge: badge, detail: { EmptyView() })
  }
}

private struct EditorBarActionFrameKey: EnvironmentKey {
  static let defaultValue: (UUID, CGRect?) -> Void = { _, _ in }
}

extension EnvironmentValues {
  var editorBarActionFrame: (UUID, CGRect?) -> Void {
    get { self[EditorBarActionFrameKey.self] }
    set { self[EditorBarActionFrameKey.self] = newValue }
  }
}
