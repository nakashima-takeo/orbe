import AppKit
import SwiftUI

struct EditorDockRoot: View {
  let shell: EditorShellModel
  let popup: EditorPopup
  let commitPopup: ScmCommitPopup
  let reviewPopup: PrReviewPopup
  let localization: LocalizationStore
  let fontResolver: ChromeFontResolver
  let translucency: ChromeTranslucency
  let framesDidChange: ([CGRect]) -> Void

  static let margin = EditorItemListRoot.margin
  static let space = "editorDock"

  var body: some View {
    EditorDockStack(cardsTop: shell.bodyBandHeight) {
      if popup.isOpen, let owner = popup.owner { owner.popupContent().id(popup.openCount) }
    } cards: {
      switch shell.panel.screen {
      case .changes: changesCards
      case .pullRequest: pullRequestCards
      case .files: EmptyView()
      }
    }
    .padding(Self.margin)
    .coordinateSpace(.named(Self.space))
    .onPreferenceChange(EditorDockFramesKey.self) { framesDidChange($0) }
    .environment(\.localization, localization)
    .environment(\.chromeFontResolver, fontResolver)
    .environment(\.chromeTranslucency, translucency)
  }
}

struct EditorDockStack<Popup: View, Cards: View>: View {
  var cardsTop: CGFloat = 0
  @ViewBuilder let popup: () -> Popup
  @ViewBuilder let cards: () -> Cards

  var body: some View {
    EditorDockLayout(cardsTop: cardsTop) {
      ForEach(subviews: popup()) { item in
        item.layoutValue(key: EditorDockPopupKey.self, value: true)
      }
      cards()
    }
  }
}

private struct EditorDockLayout: Layout {
  let cardsTop: CGFloat

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    proposal.replacingUnspecifiedDimensions()
  }

  func placeSubviews(
    in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
  ) {
    let gap = Theme.Layout.editorDockGap
    let cards = subviews.filter { !$0[EditorDockPopupKey.self] }
    let cardSizes = cards.map {
      $0.sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
    }
    let cardsHeight = cardSizes.reduce(0) { $0 + $1.height + gap }
    var y = bounds.minY
    for popup in subviews where popup[EditorDockPopupKey.self] {
      let width = min(Theme.Layout.editorPopupWidth, bounds.width)
      let ceiling = max(0, bounds.maxY - y - cardsHeight)
      let height = min(
        popup.sizeThatFits(ProposedViewSize(width: width, height: ceiling)).height, ceiling)
      popup.place(
        at: CGPoint(x: bounds.maxX - width, y: y), anchor: .topLeading,
        proposal: ProposedViewSize(width: width, height: height))
      y += height + gap
    }
    y = max(y, bounds.minY + cardsTop)
    for (card, size) in zip(cards, cardSizes) {
      let width = min(size.width, bounds.width)
      card.place(
        at: CGPoint(x: bounds.maxX - width, y: y), anchor: .topLeading,
        proposal: ProposedViewSize(width: width, height: size.height))
      y += size.height + gap
    }
  }
}

private struct EditorDockPopupKey: LayoutValueKey {
  static let defaultValue = false
}

struct EditorDockFramesKey: PreferenceKey {
  static let defaultValue: [CGRect] = []

  static func reduce(value: inout [CGRect], nextValue: () -> [CGRect]) {
    value.append(contentsOf: nextValue())
  }
}

extension View {
  func editorDockItem() -> some View {
    modifier(EditorDockFrame())
  }
}

private struct EditorDockFrame: ViewModifier {
  func body(content: Content) -> some View {
    content.background(
      GeometryReader { geometry in
        Color.clear.preference(
          key: EditorDockFramesKey.self,
          value: [geometry.frame(in: .named(EditorDockRoot.space))])
      })
  }
}

final class EditorDockHost: NSHostingView<EditorDockRoot> {
  var itemFrames: [CGRect] = []

  override var acceptsFirstResponder: Bool { false }

  override func hitTest(_ point: NSPoint) -> NSView? {
    let local = convert(point, from: superview)
    guard itemFrames.contains(where: { $0.contains(local) }) else { return nil }
    return super.hitTest(point)
  }

  override func rightMouseDown(with event: NSEvent) {}
}

struct EditorPopupGround<Content: View>: View {
  var tint: Color?
  @ViewBuilder let content: () -> Content

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: Theme.Layout.editorPopupRadius)
    GlassPanel(level: .popup, cornerRadius: Theme.Layout.editorPopupRadius) {
      content()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(alignment: .top) {
          if let tint {
            LinearGradient(
              colors: [tint.opacity(Theme.Opacity.editorPopupTintTop), tint.opacity(0)],
              startPoint: .top, endPoint: .bottom
            )
            .frame(height: Theme.Layout.editorPopupTintHeight)
          }
        }
    }
    .overlay {
      if let tint {
        shape.strokeBorder(
          tint.opacity(Theme.Opacity.editorPopupTintBorder), lineWidth: Theme.Stroke.hairline)
      }
    }
    .shadow(
      color: tint?.opacity(Theme.Opacity.editorPopupTintGlow) ?? .clear,
      radius: tint == nil ? 0 : Theme.Layout.editorPopupGlow
    )
    .editorDockItem()
  }
}

struct EditorCardGround<Content: View>: View {
  var border: Color?
  @ViewBuilder let content: () -> Content

  var body: some View {
    GlassPanel(level: .popup, cornerRadius: Theme.Layout.editorCardRadius) {
      content().frame(minHeight: Theme.Layout.editorCardMinHeight)
    }
    .overlay {
      if let border {
        RoundedRectangle(cornerRadius: Theme.Layout.editorCardRadius)
          .strokeBorder(border, lineWidth: Theme.Stroke.hairline)
      }
    }
    .editorDockItem()
  }
}

struct EditorFailureCard: View {
  let text: String
  let dismiss: () -> Void
  @Environment(\.localization) private var l10n
  @State private var hovering = false

  var body: some View {
    EditorCardGround(border: Color.theme.danger.opacity(Theme.Opacity.editorFailureBorder)) {
      HStack(alignment: .top, spacing: 0) {
        Text(text)
          .font(Font.theme.editorDockCard)
          .lineSpacing(
            Theme.Typography.editorDockCard.extraLeading(
              lineHeight: Theme.Typography.editorDockCardLineHeight)
          )
          .foregroundStyle(Color.theme.danger)
          .textSelection(.enabled)
          .fixedSize(horizontal: false, vertical: true)
          .padding(.leading, Theme.Layout.editorCardPadX)
          .padding(.vertical, Theme.Layout.editorCardPadY)
        close
      }
    }
  }

  private var close: some View {
    let label = l10n.string(.editorDockCardClose)
    return EditorGlyphView(
      glyph: EditorGlyphs.close, size: Theme.Layout.editorCardCloseGlyph,
      color: hovering ? Color.theme.editorText : Color.theme.editorMuted
    )
    .frame(width: Theme.Layout.editorCardClose, height: Theme.Layout.editorCardClose)
    .background(
      RoundedRectangle(cornerRadius: Theme.Layout.editorCardCloseRadius)
        .fill(
          hovering ? Color.theme.surfaceInk.opacity(Theme.Opacity.editorCardCloseHover) : .clear)
    )
    .contentShape(Rectangle())
    .onHover { hovering = $0 }
    .onTapGesture(perform: dismiss)
    .help(label)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(label)
    .accessibilityAddTraits(.isButton)
    .padding(Theme.Layout.editorCardClosePad)
  }
}
