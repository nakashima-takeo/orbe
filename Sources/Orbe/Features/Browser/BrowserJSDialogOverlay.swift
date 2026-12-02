import AppKit
import Observation
import SwiftUI

/// ビュー内 JS ダイアログオーバーレイの観測モデル。
@Observable @MainActor
final class BrowserJSDialogOverlayModel {
  var presentation: BrowserJSDialogPresentation?
  var promptText = ""
  var suppressFurther = false
  var focusToken = 0
  @ObservationIgnored var canFocusPrompt: () -> Bool = { true }
  @ObservationIgnored var onRespond: (BrowserJSDialogResponse, Bool) -> Void = { _, _ in }

  func present(_ next: BrowserJSDialogPresentation?) {
    if presentation?.id == next?.id { return }
    presentation = next
    suppressFurther = false
    if case .prompt(_, let defaultText) = next?.kind {
      promptText = defaultText
      focusToken = max(1, focusToken &+ 1)
    } else {
      promptText = ""
    }
  }

  func confirmCurrent() {
    guard let presentation else { return }
    switch presentation.kind {
    case .alert, .confirm:
      onRespond(.ok(promptText: nil), suppressFurther)
    case .prompt:
      onRespond(.ok(promptText: promptText), suppressFurther)
    }
  }

  func cancelCurrent() {
    guard presentation != nil else { return }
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

      if let presentation = model.presentation {
        dialogCard(for: presentation)
          .padding(Theme.Space.bar)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .environment(\.localization, localization)
  }

  private func dialogCard(for presentation: BrowserJSDialogPresentation) -> some View {
    GlassPanel(level: .popup, cornerRadius: Theme.Layout.browserDialogRadius) {
      VStack(alignment: .leading, spacing: Theme.Space.beat) {
        titleView(for: presentation)

        ScrollView(.vertical) {
          Text(messageText(for: presentation))
            .font(Font.theme.browserSidebarTab)
            .foregroundStyle(Color.theme.textSecondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .textSelection(.enabled)
        }
        .scrollIndicators(.never)
        .frame(maxHeight: 160)
        .fixedSize(horizontal: false, vertical: true)

        if case .prompt = presentation.kind {
          promptField(for: presentation)
        }
        if presentation.showsSuppressOption {
          suppressCheckboxRow
        }
        actionButtons(for: presentation)
      }
      .padding(Theme.Space.bar)
      .frame(maxWidth: Theme.Layout.browserDialogMaxWidth)
    }
  }

  private func promptField(for presentation: BrowserJSDialogPresentation) -> some View {
    BrowserInlineTextField(
      text: $model.promptText,
      placeholder: "",
      font: Theme.Typography.browserSidebarTab,
      focusToken: model.focusToken,
      selectAllOnFocus: true,
      canFocus: { model.presentation?.id == presentation.id && model.canFocusPrompt() },
      onCommit: { _ in
        guard NSApp.currentEvent.map({ $0.type == .keyDown && $0.isARepeat }) != true else {
          return false
        }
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

  private func actionButtons(for presentation: BrowserJSDialogPresentation) -> some View {
    HStack(spacing: Theme.Space.step) {
      Spacer(minLength: 0)
      if case .alert = presentation.kind {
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

  private func titleView(for presentation: BrowserJSDialogPresentation) -> some View {
    Group {
      if let originHost = presentation.originHost {
        let template = localization.string(originTitleKey(for: presentation.kind))
        let parts = Self.splitTitleTemplate(template)
        HStack(spacing: 0) {
          if !parts.prefix.isEmpty {
            Text(parts.prefix)
              .font(Font.theme.browserDialogTitle)
              .foregroundStyle(Color.theme.textPrimary)
              .lineLimit(1)
              .layoutPriority(1)
          }
          Text(originHost)
            .font(Font.theme.browserDialogTitle)
            .foregroundStyle(Color.theme.textPrimary)
            .lineLimit(1)
            .truncationMode(.head)
          if !parts.suffix.isEmpty {
            Text(parts.suffix)
              .font(Font.theme.browserDialogTitle)
              .foregroundStyle(Color.theme.textPrimary)
              .lineLimit(1)
              .layoutPriority(1)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      } else {
        Text(localization.string(genericTitleKey(for: presentation.kind)))
          .font(Font.theme.browserDialogTitle)
          .foregroundStyle(Color.theme.textPrimary)
          .lineLimit(1)
          .truncationMode(.tail)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
    }
    .environment(\.layoutDirection, .leftToRight)
  }

  private func originTitleKey(for kind: BrowserJSDialogKind) -> L10nKey {
    switch kind {
    case .alert: .browserDialogTitleAlert
    case .confirm: .browserDialogTitleConfirm
    case .prompt: .browserDialogTitlePrompt
    }
  }

  private func genericTitleKey(for kind: BrowserJSDialogKind) -> L10nKey {
    switch kind {
    case .alert: .browserDialogTitleAlertGeneric
    case .confirm: .browserDialogTitleConfirmGeneric
    case .prompt: .browserDialogTitlePromptGeneric
    }
  }

  private static func splitTitleTemplate(_ template: String) -> (prefix: String, suffix: String) {
    guard let range = template.range(of: "%@") else {
      return (template, "")
    }
    return (String(template[..<range.lowerBound]), String(template[range.upperBound...]))
  }

  private func messageText(for presentation: BrowserJSDialogPresentation) -> String {
    switch presentation.kind {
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
