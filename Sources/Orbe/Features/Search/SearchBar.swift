import AppKit
import SwiftUI

final class SearchBar: SurfaceFrontView<SearchField> {
  static let barWidth: CGFloat = SearchField.fieldWidth + Theme.Space.step * 2
  static let trailingInset: CGFloat = Theme.Space.bar

  private let model = SearchBarModel()

  var onNeedleChange: ((String) -> Void)? {
    didSet { model.onNeedleChange = onNeedleChange }
  }
  var onNext: (() -> Void)? { didSet { model.onNext = onNext } }
  var onPrev: (() -> Void)? { didSet { model.onPrev = onPrev } }
  var onClose: (() -> Void)? { didSet { model.onClose = onClose } }

  init(translucency: ChromeTranslucency, localization: LocalizationStore) {
    super.init(
      rootView: SearchField(model: model, translucency: translucency, localization: localization))
    translatesAutoresizingMaskIntoConstraints = false
  }
  required init?(coder: NSCoder) { fatalError("not supported") }

  func focusField() {
    model.focusRequested = true
  }

  func fieldFocusRestorer() -> (() -> Void)? {
    guard let editor = window?.firstResponder as? NSTextView, editor.isDescendant(of: self),
      let field = editor.delegate as? NSTextField
    else { return nil }
    let selection = editor.selectedRange()
    return {
      field.window?.makeFirstResponder(field)
      field.currentEditor()?.selectedRange = selection
    }
  }

  func updateCount(selected: Int?, total: Int?, limited: Bool = false) {
    model.updateCount(selected: selected, total: total, limited: limited)
  }
}

@MainActor @Observable final class SearchBarModel {
  var needle = ""
  var focused = false {
    didSet { if focused != oldValue { onFocusChange?() } }
  }
  var matchTotal: Int?
  var matchSelected: Int?
  var matchLimited = false
  var showsUnknownPosition = false
  var countIsNoMatch: Bool { matchTotal == 0 }
  var focusRequested = false

  var onNeedleChange: ((String) -> Void)?
  var onNext: (() -> Void)?
  var onPrev: (() -> Void)?
  var onClose: (() -> Void)?
  var onFocusChange: (() -> Void)?

  var typing: Bool { focused && !needle.isEmpty }

  func updateCount(selected: Int?, total: Int?, limited: Bool = false) {
    let total = needle.isEmpty ? nil : total
    let hasMatches = (total ?? 0) > 0
    matchTotal = total
    matchSelected = hasMatches ? selected : nil
    matchLimited = hasMatches && limited
  }

  func countText(_ localization: LocalizationStore) -> String? {
    guard let total = matchTotal else { return nil }
    if total == 0 { return localization.string(.searchNoMatch) }
    let shownTotal = matchLimited ? "\(total)+" : "\(total)"
    if let selected = matchSelected { return "\(selected)/\(shownTotal)" }
    if showsUnknownPosition { return "?/\(shownTotal)" }
    if matchLimited { return shownTotal }
    return localization.plural(total, one: .searchMatchesOne, other: .searchMatchesOther)
  }
}

struct SearchField: View {
  static let fieldWidth: CGFloat = 256

  @Bindable var model: SearchBarModel
  var translucency = ChromeTranslucency()
  var localization = LocalizationStore(language: .systemDefault)
  @FocusState private var isFocused: Bool

  var body: some View {
    SearchFieldShell(model: model, translucency: translucency, localization: localization) {
      TextField("", text: $model.needle)
        .textFieldStyle(.plain)
        .font(Font.theme.body)
        .foregroundStyle(Color.theme.textPrimary)
        .focused($isFocused)
        .imePlaceholder(
          localization.string(.searchPlaceholder), showWhenEmpty: model.needle.isEmpty,
          focused: isFocused, font: Font.theme.body, color: Color.theme.textMuted
        )
        .onSubmit { model.onNext?() }
        .onKeyPress { press in
          guard press.key == .return, press.modifiers.contains(.shift) else { return .ignored }
          model.onPrev?()
          return .handled
        }
        .onKeyPress(.escape) {
          model.onClose?()
          return .handled
        }
    }
    .onChange(of: isFocused) { model.focused = isFocused }
    .onChange(of: model.needle) { model.onNeedleChange?(model.needle) }
    .onChange(of: model.focusRequested, initial: true) {
      guard model.focusRequested else { return }
      model.focusRequested = false
      isFocused = true
    }
  }
}

#if DEBUG
  enum SearchBarFixtures {
    enum State: String, CaseIterable {
      case empty
      case typing
      case noMatch = "no-match"
      case match
      case overflow
    }

    @MainActor static func model(_ state: State) -> SearchBarModel {
      let model = SearchBarModel()
      switch state {
      case .empty:
        break
      case .typing:
        model.needle = "needle"
        model.focused = true
      case .noMatch:
        model.needle = "zzz"
        model.focused = true
        model.matchTotal = 0
      case .match:
        model.needle = "fn"
        model.focused = true
        model.matchSelected = 2
        model.matchTotal = 7
      case .overflow:
        model.needle = "very_long_search_needle_overflow"
        model.focused = true
        model.matchSelected = 128
        model.matchTotal = 4096
      }
      return model
    }

    @MainActor static func view(_ state: State) -> some View {
      SearchField(model: model(state))
    }

    @MainActor static func gallery() -> some View {
      VStack(alignment: .leading, spacing: Theme.Space.bar) {
        ForEach(State.allCases, id: \.self) { state in
          VStack(alignment: .leading, spacing: Theme.Space.hair) {
            Text(state.rawValue)
              .font(Font.theme.meta)
              .foregroundStyle(Color.theme.textMuted)
            view(state)
          }
        }
      }
      .padding(Theme.Space.phrase)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      .background(Color.theme.bgBase)
    }
  }

  #Preview("SearchBar — states") {
    SearchBarFixtures.gallery()
      .frame(width: 320, height: 400)
  }
#endif
