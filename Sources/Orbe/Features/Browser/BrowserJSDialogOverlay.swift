import AppKit
import Observation
import SwiftUI

/// ビュー内 JS ダイアログオーバーレイの観測モデル。
@Observable @MainActor
final class BrowserJSDialogOverlayModel {
  var request: BrowserJSDialogRequest?
  var promptText = ""
  var suppressFurther = false
  var focusToken = 0
  var onRespond: (BrowserJSDialogResponse, Bool) -> Void = { _, _ in }

  func present(_ next: BrowserJSDialogRequest?) {
    if request?.id == next?.id { return }
    request = next
    suppressFurther = false
    if case .prompt(_, let defaultText) = next?.kind {
      promptText = defaultText
      focusToken = max(1, focusToken &+ 1)
    } else {
      promptText = ""
    }
  }

  func confirmCurrent() {
    guard let request else { return }
    switch request.kind {
    case .alert, .confirm:
      onRespond(.ok(promptText: nil), suppressFurther)
    case .prompt:
      onRespond(.ok(promptText: promptText), suppressFurther)
    }
  }

  func cancelCurrent() {
    guard request != nil else { return }
    onRespond(.cancel, suppressFurther)
  }
}

/// `NSAlert` / OS シートを使わずブラウザ層内で応答する JS ダイアログカード（`alert` / `confirm` / `prompt`）。
struct BrowserJSDialogOverlay: View {
  @Bindable var model: BrowserJSDialogOverlayModel
  let localization: LocalizationStore

  var body: some View {
    ZStack {
      Color.theme.browserDialogScrim
        .contentShape(Rectangle())

      if let request = model.request {
        dialogCard(for: request)
          .padding(Theme.Space.bar)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .environment(\.localization, localization)
  }

  private func dialogCard(for request: BrowserJSDialogRequest) -> some View {
    GlassPanel(level: .popup, cornerRadius: Theme.Layout.browserDialogRadius) {
      VStack(alignment: .leading, spacing: Theme.Space.beat) {
        Text(titleText(for: request))
          .font(Font.theme.browserDialogTitle)
          .foregroundStyle(Color.theme.textPrimary)
          .lineLimit(1)
          .truncationMode(.tail)

        ScrollView(.vertical) {
          Text(messageText(for: request))
            .font(Font.theme.browserSidebarTab)
            .foregroundStyle(Color.theme.textSecondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .textSelection(.enabled)
        }
        .scrollIndicators(.never)
        .frame(maxHeight: 160)
        .fixedSize(horizontal: false, vertical: true)

        if case .prompt = request.kind {
          promptField(for: request)
        }
        if request.showsSuppressOption {
          suppressCheckboxRow
        }
        actionButtons(for: request)
      }
      .padding(Theme.Space.bar)
      .frame(maxWidth: Theme.Layout.browserDialogMaxWidth)
    }
  }

  private func promptField(for request: BrowserJSDialogRequest) -> some View {
    BrowserInlineTextField(
      text: $model.promptText,
      placeholder: "",
      font: Theme.Typography.browserSidebarTab,
      focusToken: model.focusToken,
      selectAllOnFocus: true,
      canFocus: { model.request?.id == request.id },
      onCommit: { _ in
        model.confirmCurrent()
        return true
      },
      onCancel: {
        model.cancelCurrent()
      }
    )
    .padding(.horizontal, Theme.Space.step)
    .frame(height: 30)
    .background(
      RoundedRectangle(cornerRadius: Theme.Radius.row)
        .fill(Color.theme.surfaceInk.opacity(Theme.Opacity.browserURLFill))
    )
    .overlay(
      RoundedRectangle(cornerRadius: Theme.Radius.row)
        .strokeBorder(
          Color.theme.accentPrimary.opacity(Theme.Opacity.browserURLFocusBorder),
          lineWidth: Theme.Stroke.hairline)
    )
  }

  private func actionButtons(for request: BrowserJSDialogRequest) -> some View {
    HStack(spacing: Theme.Space.step) {
      Spacer(minLength: 0)
      if case .alert = request.kind {
        EmptyView()
      } else {
        BrowserPopoverActionButton(
          title: localization.string(.browserActionCancel),
          style: .secondary,
          action: model.cancelCurrent)
      }
      BrowserPopoverActionButton(
        title: localization.string(.browserDialogOK),
        style: .primary,
        action: model.confirmCurrent)
    }
  }

  private var suppressCheckboxRow: some View {
    HStack(spacing: Theme.Space.step) {
      ZStack {
        RoundedRectangle(cornerRadius: 4)
          .fill(model.suppressFurther ? Color.theme.accentPrimary : Color.theme.browserSunken)
          .overlay(
            RoundedRectangle(cornerRadius: 4)
              .strokeBorder(
                model.suppressFurther
                  ? Color.theme.accentPrimary : Color.theme.surfaceInk.opacity(0.22),
                lineWidth: Theme.Stroke.hairline)
          )
        if model.suppressFurther {
          BrowserGlyphView(glyph: BrowserGlyphs.check, size: 10, color: Color.theme.onAccent)
        }
      }
      .frame(width: 15, height: 15)

      Text(localization.string(.browserDialogSuppress))
        .font(Font.theme.browserSidebarAction)
        .foregroundStyle(Color.theme.textSecondary)
        .lineLimit(2)
      Spacer(minLength: 0)
    }
    .contentShape(Rectangle())
    .onTapGesture { model.suppressFurther.toggle() }
  }

  private func titleText(for request: BrowserJSDialogRequest) -> String {
    switch request.kind {
    case .alert:
      localization.format(.browserDialogTitleAlert, request.originHost)
    case .confirm:
      localization.format(.browserDialogTitleConfirm, request.originHost)
    case .prompt:
      localization.format(.browserDialogTitlePrompt, request.originHost)
    }
  }

  private func messageText(for request: BrowserJSDialogRequest) -> String {
    switch request.kind {
    case .alert(let message), .confirm(let message), .prompt(let message, _):
      return message
    }
  }
}

/// ビュー内 JS ダイアログの host。表示中は背面への右クリック・スクロール貫通を防ぐ。
final class BrowserJSDialogHost: NSHostingView<BrowserJSDialogOverlay> {
  override var acceptsFirstResponder: Bool { true }
  override func rightMouseDown(with event: NSEvent) {}
  override func otherMouseDown(with event: NSEvent) {}
  override func scrollWheel(with event: NSEvent) {}
}
