import Markdown
import SwiftUI

struct UpdateChangesCard: View {
  let state: UpdateState
  let maxHeight: CGFloat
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
      .frame(width: 450, alignment: .leading)
    }
    .frame(maxHeight: maxHeight)
  }

  private func notesScroll(_ markdown: String) -> some View {
    ScrollView {
      UpdateNotesView(markdown: markdown)
        .padding(.top, Theme.Space.bar - 2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
          GeometryReader { geo in
            Color.clear.preference(key: UpdateNotesHeightKey.self, value: geo.size.height)
          })
    }
    .frame(maxHeight: notesContentHeight)
    .scrollIndicators(.automatic)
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

struct UpdateNotes: Equatable {
  enum ElementKind: Equatable {
    case item
    case paragraph
  }

  enum Category: Equatable {
    case feature
    case improvement
    case fix
    case neutral

    init(title: String?) {
      switch title?.trimmingCharacters(in: .whitespaces) {
      case "新機能": self = .feature
      case "改善": self = .improvement
      case "修正": self = .fix
      default: self = .neutral
      }
    }
  }

  struct Element: Equatable {
    let kind: ElementKind
    let text: AttributedString
  }

  struct Section: Equatable {
    let title: String?
    let category: Category
    let elements: [Element]
  }

  let sections: [Section]

  private static let inlineStyle = MarkdownInline.Style(inlineCodeBackground: .clear)

  init(markdown: String) {
    var built: [(title: String?, elements: [Element])] = []
    func append(_ kind: ElementKind, _ text: AttributedString) {
      guard !String(text.characters).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
        return
      }
      if built.isEmpty { built.append((title: nil, elements: [])) }
      built[built.count - 1].elements.append(Element(kind: kind, text: text))
    }
    func appendItems(_ list: UnorderedList) {
      for item in list.listItems {
        var text = AttributedString()
        for paragraph in item.blockChildren.compactMap({ $0 as? Paragraph }) {
          if !text.characters.isEmpty { text += AttributedString(" ") }
          text += MarkdownInline.attributed(of: paragraph, style: Self.inlineStyle)
        }
        append(.item, text)
        for nested in item.blockChildren.compactMap({ $0 as? UnorderedList }) {
          appendItems(nested)
        }
      }
    }
    for block in Document(parsing: markdown).children {
      switch block {
      case let heading as Heading:
        built.append((title: heading.plainText, elements: []))
      case let list as UnorderedList:
        appendItems(list)
      case let paragraph as Paragraph:
        append(.paragraph, MarkdownInline.attributed(of: paragraph, style: Self.inlineStyle))
      default:
        break
      }
    }
    sections = built.map {
      Section(title: $0.title, category: Category(title: $0.title), elements: $0.elements)
    }
  }
}

struct UpdateNotesView: View {
  private let notes: UpdateNotes

  init(markdown: String) {
    notes = UpdateNotes(markdown: markdown)
  }

  private static func accent(_ category: UpdateNotes.Category) -> Color {
    switch category {
    case .feature: Color.theme.stateWorking
    case .improvement: Color.theme.stateWaiting
    case .fix: Color.theme.textMuted
    case .neutral: Color.theme.textPrimary
    }
  }

  private static func marker(_ category: UpdateNotes.Category) -> String {
    switch category {
    case .feature, .improvement: "＋"
    case .fix: "✓"
    case .neutral: "•"
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: Theme.Space.beat) {
      ForEach(Array(notes.sections.enumerated()), id: \.offset) { _, section in
        let accent = Self.accent(section.category)
        VStack(alignment: .leading, spacing: Theme.Space.note) {
          if let title = section.title {
            Text(title)
              .font(Font.theme.meta.weight(.bold))
              .foregroundStyle(accent)
              .tracking(Theme.Typography.trackingLabel)
          }
          ForEach(Array(section.elements.enumerated()), id: \.offset) { _, element in
            switch element.kind {
            case .item:
              HStack(alignment: .firstTextBaseline, spacing: Theme.Space.step) {
                Text(Self.marker(section.category))
                  .font(Font.theme.body)
                  .foregroundStyle(accent)
                  .frame(width: Theme.Space.beat)
                noteText(element.text)
              }
            case .paragraph:
              noteText(element.text)
            }
          }
        }
      }
    }
  }

  private static let bodyLineSpacing: CGFloat =
    Theme.Typography.body.pointSize * Theme.Typography.lineBody - 15

  private func noteText(_ text: AttributedString) -> some View {
    Text(text)
      .font(Font.theme.body)
      .lineSpacing(Self.bodyLineSpacing)
      .foregroundStyle(Color.theme.textSecondary)
      .fixedSize(horizontal: false, vertical: true)
      .padding(.vertical, Self.bodyLineSpacing / 2)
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
