import AppKit
import SwiftUI

struct DSTab: View {
  let title: String
  var active: Bool = false
  var stateGlyph: AgentStateIcon.Kind?
  var stateSymbol: String?
  var mark: MarkGlyphKind?
  var trailingMark: MarkGlyphKind?
  var trailingMarkLabel: String?
  var padX: CGFloat = Theme.Space.step
  var action: () -> Void = {}
  var onMiddleClick: () -> Void = {}
  var divided: Bool = false
  var receded: Bool = false

  var editing: Bool = false
  var editingText: Binding<String> = .constant("")
  var editFocusToken: Int = 0
  var editPlaceholder: String = ""
  var onSubmit: () -> Void = {}
  var onCancel: () -> Void = {}

  @Environment(\.chromeFontResolver) private var fontResolver

  @FocusState private var focused: Bool
  @State private var didFocus = false

  static let glyphSize: CGFloat = 12
  static let trailingMarkSize: CGFloat = 10

  private var selected: Bool { active || editing }
  private var inverted: Bool { selected && !receded }
  private var selectedFill: Color {
    receded ? Color.theme.tabActiveBgInactive : Color.theme.textPrimary
  }
  private var selectedText: Color { receded ? Color.theme.textPrimary : Color.theme.tabActiveText }
  private var titleColor: Color {
    selected ? selectedText : receded ? Color.theme.textMuted : Color.theme.textSecondary
  }
  private var trailingMarkColor: Color {
    guard selected else { return titleColor }
    return receded ? Color.theme.textSecondary : Color.theme.textSecondaryInverse
  }

  var body: some View {
    HStack(spacing: Theme.Space.note) {
      if let mark {
        MarkGlyph(kind: mark, width: Theme.Layout.homeCellGlyph, color: titleColor)
      }
      if let stateGlyph {
        StatusGlyphView(
          kind: stateGlyph, size: Self.glyphSize, workingStroke: 1.6,
          color: inverted ? stateGlyph.inverseColor : nil,
          checkStroke: inverted ? Color.theme.textPrimary : nil,
          symbol: stateSymbol)
      }
      if editing {
        titleField
      } else {
        Text(fontResolver.attributed(title, base: fontResolver.tabTitleFont))
          .font(Font(fontResolver.tabTitleFont as CTFont))
          .foregroundStyle(titleColor)
          .lineLimit(1)
          .truncationMode(.tail)
      }
      if let trailingMark {
        MarkGlyph(kind: trailingMark, width: Self.trailingMarkSize, color: trailingMarkColor)
          .accessibilityElement(children: .ignore)
          .accessibilityLabel(trailingMarkLabel ?? "")
          .accessibilityHidden(trailingMarkLabel == nil)
      }
    }
    .padding(.horizontal, padX)
    .frame(maxWidth: Chrome.tabMaxWidth, maxHeight: .infinity, alignment: .leading)
    .background(
      Rectangle().fill(selected ? selectedFill : .clear)
        .padding(.leading, divided ? Theme.Stroke.hairline : 0)
    )
    .overlay(alignment: .leading) {
      if divided {
        Rectangle().fill(Color.theme.tabDivider).frame(width: Theme.Stroke.hairline)
      }
    }
    .contentShape(Rectangle())
    .modifier(TapUnless(disabled: editing, action: action))
    .overlay(MiddleClickCatcher(onMiddleClick: onMiddleClick))
  }

  private var titleField: some View {
    TextField("", text: editingText)
      .textFieldStyle(.plain)
      .font(Font(fontResolver.tabTitleFont as CTFont))
      .foregroundStyle(selectedText)
      .tint(Color.theme.accentPrimary)
      .lineLimit(1)
      .focused($focused)
      .imePlaceholder(
        editPlaceholder, showWhenEmpty: editingText.wrappedValue.isEmpty, focused: focused,
        font: Font(fontResolver.tabTitleFont as CTFont), color: Color.theme.textMuted
      )
      .frame(maxWidth: .infinity)
      .onSubmit(onSubmit)
      .onKeyPress(.escape) {
        onCancel(); return .handled
      }
      .onChange(of: editFocusToken, initial: true) { focused = true }
      .onChange(of: focused) { _, now in
        if now { didFocus = true } else if didFocus { onCancel() }
      }
      .background(FieldEditorSelectAll(token: editFocusToken))
  }
}

private struct TapUnless: ViewModifier {
  let disabled: Bool
  let action: () -> Void
  func body(content: Content) -> some View {
    if disabled { content } else { content.onTapGesture(perform: action) }
  }
}

struct MiddleClickCatcher: NSViewRepresentable {
  let onMiddleClick: () -> Void

  func makeNSView(context: Context) -> CatcherView { CatcherView(onMiddleClick: onMiddleClick) }

  func updateNSView(_ nsView: CatcherView, context: Context) {
    nsView.onMiddleClick = onMiddleClick
  }

  final class CatcherView: NSView {
    var onMiddleClick: () -> Void

    init(onMiddleClick: @escaping () -> Void) {
      self.onMiddleClick = onMiddleClick
      super.init(frame: .zero)
    }
    required init?(coder: NSCoder) { fatalError("not supported") }

    override func hitTest(_ point: NSPoint) -> NSView? {
      guard let event = NSApp.currentEvent, event.type == .otherMouseDown, event.buttonNumber == 2
      else { return nil }
      return super.hitTest(point)
    }

    override func otherMouseDown(with event: NSEvent) {
      guard event.buttonNumber == 2 else { return super.otherMouseDown(with: event) }
      onMiddleClick()
    }
  }
}

private struct FieldEditorSelectAll: NSViewRepresentable {
  let token: Int
  func makeNSView(context: Context) -> NSView { NSView(frame: .zero) }
  func updateNSView(_ nsView: NSView, context: Context) {
    guard token != context.coordinator.lastToken else { return }
    context.coordinator.lastToken = token
    DispatchQueue.main.async {
      (nsView.window?.firstResponder as? NSTextView)?.selectAll(nil)
    }
  }
  func makeCoordinator() -> Coordinator { Coordinator() }
  final class Coordinator { var lastToken = Int.min }
}

#Preview("DSTab") {
  HStack(spacing: Chrome.tabGap) {
    DSTabSegment { DSTab(title: "src/renderer", active: true, stateGlyph: .working) }
    DSTabSegment { DSTab(title: "libghostty", stateGlyph: .waiting) }
    DSTabSegment { DSTab(title: "tests") }
    DSTabSegment { DSTab(title: "docs/spec", stateGlyph: .done) }
  }
  .tabRowShell()
  .padding(Theme.Space.phrase)
  .background(Color.theme.bgBase)
}
