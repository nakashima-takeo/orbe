#if DEBUG
  import AppKit
  import SwiftUI

  extension EditorShellFixtures {
    @MainActor @Observable final class DockPopupOwner: EditorPopupOwner {
      @ObservationIgnored private weak var popup: EditorPopup?
      var tint: Color?
      var showsMenu = false
      @ObservationIgnored private(set) var openCount = 0
      @ObservationIgnored private(set) var closings: [EditorDismissal] = []
      @ObservationIgnored private(set) var keys: [String] = []
      @ObservationIgnored let field = MessageTextView(
        metrics: .init(
          font: .systemFont(ofSize: 12.5), height: 30, lineHeight: 20, leading: 0, trailing: 0))
      @ObservationIgnored private let scroll = MessageScrollView()
      @ObservationIgnored private var wantsFocus = false

      init(popup: EditorPopup?, tint: Color? = nil) {
        self.popup = popup
        self.tint = tint
        field.placeholder = "メッセージ"
        field.onEscape = { [weak self] in self?.popup?.close(.escape) }
        field.onWindow = { [weak self] in self?.applyFocus() }
        scroll.documentView = field
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.hasHorizontalScroller = false
        field.autoresizingMask = [.width]
      }

      func popupContent() -> AnyView {
        let scroll = scroll
        let field = field
        let commit: () -> Void = { [weak self] in self?.popup?.close(.owner) }
        return AnyView(
          VStack(alignment: .trailing, spacing: Theme.Layout.editorDockGap) {
            EditorPopupGround(tint: tint) {
              HStack(alignment: .top, spacing: 9) {
                Text("❯")
                  .font(Font.theme.editorBarAction)
                  .foregroundStyle(Color.theme.accentBright)
                  .frame(height: Theme.Layout.editorLargeButton)
                DockField(scroll: scroll, field: field)
                EditorLargeButton(
                  title: "コミット", key: .glyph(EditorGlyphs.returnKey), ground: .accent,
                  action: commit)
              }
              .padding(.leading, 14)
              .padding([.top, .bottom, .trailing], 8)
            }
            if showsMenu { menu }
          })
      }

      private var menu: some View {
        GlassPanel(level: .popup, cornerRadius: Theme.Layout.editorCardRadius) {
          VStack(alignment: .leading, spacing: 0) {
            ForEach(["コミット (amend)", "コミットしてプッシュ", "最後のコミットを取り消す"], id: \.self) { title in
              Text(title)
                .font(Font.theme.editorEmptyText)
                .foregroundStyle(Color.theme.textPrimary)
                .padding(.horizontal, 10)
                .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
            }
          }
          .padding(5)
        }
        .frame(width: 250)
        .editorDockItem()
      }

      func popupDidOpen() {
        openCount += 1
        wantsFocus = true
        applyFocus()
      }

      func popupWillClose(_ dismissal: EditorDismissal) {
        field.confirmComposition()
        closings.append(dismissal)
      }

      func popupKeyEquivalent(_ event: NSEvent) -> Bool {
        keys.append(event.charactersIgnoringModifiers ?? "")
        guard event.charactersIgnoringModifiers == "\r" else { return false }
        popup?.close(.owner)
        return true
      }

      private func applyFocus() {
        guard wantsFocus, let window = field.window else { return }
        wantsFocus = false
        window.makeFirstResponder(field)
      }
    }

    @MainActor static var dockCards: some View {
      Group {
        EditorFailureCard(
          text:
            "コミットに失敗しました: 競合が残っています。競合を解決し、そのファイルをステージしてからコミットしてください。"
            + "（error: Committing is not possible because you have unmerged files.）",
          dismiss: {})
        EditorFailureCard(text: "プッシュに失敗しました: リモートに接続できません。", dismiss: {})
      }
    }

    @MainActor static func dock(owner: DockPopupOwner?, cards: Bool, height: CGFloat) -> some View {
      EditorDockStack {
        if let owner { owner.popupContent() }
      } cards: {
        if cards { dockCards }
      }
      .frame(width: Theme.Layout.editorDockWidth, height: height)
      .padding(EditorDockRoot.margin)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
      .background(Color.theme.bgBase)
      .environment(\.localization, LocalizationStore(language: .ja))
    }

    private struct DockField: NSViewRepresentable {
      let scroll: NSScrollView
      let field: MessageTextView

      func makeNSView(context: Context) -> NSScrollView { scroll }

      func updateNSView(_ scroll: NSScrollView, context: Context) {}

      func sizeThatFits(
        _ proposal: ProposedViewSize, nsView scroll: NSScrollView, context: Context
      ) -> CGSize? {
        let width = proposal.width ?? scroll.frame.width
        let height = field.fittingHeight(width: width, maxLines: ScmMessageField.maxLines)
        return CGSize(width: width, height: min(height, proposal.height ?? height))
      }
    }
  }
#endif
