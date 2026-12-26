import AppKit
import SwiftUI

struct UpdateChangesCard: View {
  static let cardWidth: CGFloat = 450
  static let notesWidth: CGFloat = cardWidth - Theme.Space.span * 2

  let state: UpdateState
  let maxHeight: CGFloat
  var openURL: (URL) -> Void = { NSWorkspace.shared.open($0) }
  @Environment(\.localization) private var l10n
  @State private var notesContentHeight: CGFloat = 0

  var body: some View {
    GlassPanel(level: .settings) {
      VStack(alignment: .leading, spacing: 0) {
        header
        if let notes = state.ready?.notes { notesScroll(notes) }
        footer
      }
      .padding(.vertical, Theme.Space.bar + 2)
      .padding(.horizontal, Theme.Space.span)
      .frame(width: Self.cardWidth, alignment: .leading)
    }
    .frame(maxHeight: maxHeight)
  }

  private func notesScroll(_ markdown: String) -> some View {
    ScrollView {
      UpdateNotesView(markdown: markdown, availableWidth: Self.notesWidth)
        .padding(.top, Theme.Space.bar - 2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
          GeometryReader { geo in
            Color.clear.preference(key: UpdateNotesHeightKey.self, value: geo.size.height)
          })
    }
    .frame(maxHeight: notesContentHeight)
    .scrollIndicators(.automatic)
    .environment(
      \.openURL,
      OpenURLAction { url in
        guard let safeURL = UntrustedLink(url.absoluteString, localHosts: []).webURL else {
          return .discarded
        }
        openURL(safeURL)
        return .handled
      }
    )
    .onPreferenceChange(UpdateNotesHeightKey.self) { notesContentHeight = $0 }
  }

  private var footer: some View {
    VStack(alignment: .leading, spacing: 0) {
      verifiedLine
        .padding(.top, Theme.Space.bar)
      HStack(spacing: Theme.Space.step) {
        Button {
          state.onRestartNow()
        } label: {
          Text(l10n.string(.updateRestartAndUpdate))
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(DSPrimaryButtonStyle())
        Button(l10n.string(.updateCloseButton)) { state.onCloseChanges() }
          .buttonStyle(DSSecondaryButtonStyle())
      }
      .padding(.top, Theme.Space.beat)
      Text(l10n.string(.updateSheetFootnote))
        .font(Font.theme.meta)
        .foregroundStyle(Color.theme.textMuted)
        .frame(maxWidth: .infinity)
        .padding(.top, Theme.Space.step)
    }
  }

  private var header: some View {
    HStack(alignment: .top) {
      VStack(alignment: .leading, spacing: Theme.Space.hair + 1) {
        Text(l10n.format(.updateSheetTitle, "v\(state.ready?.version ?? "")"))
          .font(Font.theme.title)
          .foregroundStyle(Color.theme.textPrimary)
        Text(metaLine)
          .font(Font.theme.meta)
          .foregroundStyle(Color.theme.textMuted)
      }
      Spacer(minLength: 0)
      Button {
        state.onCloseChanges()
      } label: {
        Text("✕")
          .font(Font.theme.label)
          .foregroundStyle(Color.theme.textMuted)
      }
      .buttonStyle(.plain)
    }
  }

  private var metaLine: String {
    var parts: [String] = []
    if let date = state.ready?.date {
      let formatter = DateFormatter()
      formatter.locale = l10n.language.dateLocale
      formatter.dateStyle = .long
      formatter.timeStyle = .none
      parts.append(formatter.string(from: date))
    }
    if let size = state.ready?.size, size > 0 {
      parts.append(UpdateByteText.string(size))
    }
    return parts.joined(separator: " · ")
  }

  private var verifiedLine: some View {
    HStack(spacing: Theme.Space.note) {
      Text("✓").foregroundStyle(Color.theme.success)
      Text(l10n.string(.updateVerifiedLine)).foregroundStyle(Color.theme.textMuted)
    }
    .font(Font.theme.meta)
    .padding(.top, Theme.Space.beat)
    .frame(maxWidth: .infinity, alignment: .leading)
    .overlay(alignment: .top) {
      Rectangle().fill(Color.theme.surface1).frame(height: Theme.Stroke.hairline)
    }
  }
}

private struct UpdateNotesHeightKey: PreferenceKey {
  static let defaultValue: CGFloat = 0
  static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
    value = max(value, nextValue())
  }
}

enum UpdateByteText {
  static func string(_ bytes: UInt64) -> String {
    let mb = Double(bytes) / 1_000_000
    return mb >= 10 ? "\(Int(mb.rounded())) MB" : String(format: "%.1f MB", mb)
  }
}

struct UpdateChangesOverlay: View {
  @Bindable var model: UpdateState
  @FocusState private var focused: Bool

  var body: some View {
    GeometryReader { geo in
      ZStack {
        Scrim(strength: .strong)
          .contentShape(Rectangle())
          .onTapGesture { model.onCloseChanges() }
        UpdateChangesCard(
          state: model, maxHeight: max(0, geo.size.height - Theme.Space.span * 2))
      }
      .frame(width: geo.size.width, height: geo.size.height)
    }
    .ignoresSafeArea()
    .focusable()
    .focusEffectDisabled()
    .focused($focused)
    .onKeyPress(.escape) {
      model.onCloseChanges()
      return .handled
    }
    .onKeyPress(.return) {
      model.onRestartNow()
      return .handled
    }
    .onChange(of: model.changesFocusToken, initial: true) { focused = true }
  }
}
