import AppKit
import SwiftUI

struct EditorItemListRoot: View {
  let itemList: EditorItemList
  let localization: LocalizationStore
  let fontResolver: ChromeFontResolver
  let translucency: ChromeTranslucency

  static let margin: CGFloat = 48
  private static let hintKeyGap: CGFloat = 5
  private static let footerTop: CGFloat = 5
  private static let footerPadTop: CGFloat = 7
  private static let footerPadBottom: CGFloat = 3
  private static let lineAlpha = 0.07
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    GlassPanel(level: .popup) {
      VStack(spacing: 0) {
        Spacer(minLength: 0)
        footer
      }
      .padding(Theme.Layout.editorItemListPad)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    .padding(Self.margin)
    .environment(\.localization, localization)
    .environment(\.chromeFontResolver, fontResolver)
    .environment(\.chromeTranslucency, translucency)
  }

  private var footer: some View {
    VStack(spacing: 0) {
      Rectangle().fill(EditorInk(scheme).hairline(Self.lineAlpha))
        .frame(height: Theme.Stroke.hairline)
        .padding(.top, Self.footerTop)
      HStack(spacing: Theme.Layout.editorItemListHintGap) {
        ForEach(Array(itemList.hints.enumerated()), id: \.offset) { _, hint in
          HStack(spacing: Self.hintKeyGap) {
            EditorKeyCap(content: hint.key)
            Text(hint.label)
              .font(Font.theme.editorItemListHint)
              .foregroundStyle(Color.theme.editorMuted)
          }
        }
        Spacer(minLength: 0)
      }
      .lineLimit(1)
      .padding(.horizontal, Theme.Layout.editorItemListRowPadX)
      .padding(.top, Self.footerPadTop)
      .padding(.bottom, Self.footerPadBottom)
    }
    .frame(height: Theme.Layout.editorItemListFooter, alignment: .top)
  }
}

struct EditorItemListRowListHost: NSViewRepresentable {
  let itemList: EditorItemList

  func makeNSView(context: Context) -> RowList<EditorItemListSource> { itemList.list }

  func sizeThatFits(
    _ proposal: ProposedViewSize, nsView: RowList<EditorItemListSource>, context: Context
  ) -> CGSize? {
    proposal.replacingUnspecifiedDimensions()
  }

  func updateNSView(_ list: RowList<EditorItemListSource>, context: Context) {}
}

final class EditorItemListHost: NSHostingView<EditorItemListRoot> {
  override var acceptsFirstResponder: Bool { false }

  override func hitTest(_ point: NSPoint) -> NSView? {
    let panel = frame.insetBy(dx: EditorItemListRoot.margin, dy: EditorItemListRoot.margin)
    return !isHidden && panel.contains(point) ? self : nil
  }

  override func rightMouseDown(with event: NSEvent) {}
}
