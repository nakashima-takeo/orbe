import SwiftUI

struct WorkspaceCreateOverlay: View {
  @Bindable var model: WorkspaceCreateModel

  private let topAnchor: CGFloat = 66
  private let cardWidth: CGFloat = 560

  var body: some View {
    GeometryReader { geo in
      ZStack(alignment: .top) {
        Scrim(strength: .normal)
          .contentShape(Rectangle())
          .onTapGesture { if !model.isCloning { model.onDismiss() } }
        WorkspaceCreateCard(model: model)
          .frame(width: min(cardWidth, geo.size.width - Theme.Space.bar * 2))
          .padding(.top, topAnchor)
          .frame(maxWidth: .infinity, alignment: .top)
      }
    }
    .ignoresSafeArea()
  }
}

struct WorkspaceCreateCard: View {
  @Bindable var model: WorkspaceCreateModel
  @Environment(\.localization) var l10n
  private enum Field { case path, name }
  @FocusState private var focus: Field?
  @State private var placement = FocusPlacement<Field>(order: [.path, .name])

  private let suggestionCap: CGFloat = 186

  var body: some View {
    GlassPanel(level: .panel) {
      VStack(alignment: .leading, spacing: 0) {
        header
        divider
        sourceTabs
        formBody
        cloneErrorBanner
        divider
        footer
      }
    }
    .onChange(of: model.focusToken, initial: true) {
      guard model.source == .folder else { return }
      DispatchQueue.main.async { place(.path) }
    }
    .onChange(of: focus) { placement.focusDidChange(to: focus, caretAtEnd: caretAtEnd) }
  }

  private func place(_ field: Field) {
    placement.place(field, focus: $focus, caretAtEnd: caretAtEnd)
  }

  private func cycleFocus(forward: Bool) -> KeyPress.Result {
    placement.cycle(forward: forward, focus: $focus, caretAtEnd: caretAtEnd)
    return .handled
  }

  private func caretAtEnd(_ field: Field) -> String? {
    switch field {
    case .path: model.path
    case .name: nil
    }
  }

  private func dismissIfIdle() {
    guard !model.isCloning else { return }
    model.onDismiss()
  }

  private var divider: some View {
    Rectangle().fill(Color.theme.surface1).frame(height: Theme.Stroke.hairline)
  }

  private var header: some View {
    HStack(spacing: Theme.Space.beat) {
      Text("◐")
        .font(Font.theme.title)
        .foregroundStyle(Color.theme.glyphGradient)
      Text(l10n.string(.wsCreateTitle))
        .font(Font.theme.title)
        .foregroundStyle(Color.theme.textPrimary)
      Spacer(minLength: Theme.Space.step)
      Text(l10n.string(.wsCreateEscBack))
        .font(Font.theme.meta)
        .foregroundStyle(Color.theme.textMuted)
        .padding(.horizontal, Theme.Space.step)
        .padding(.vertical, Theme.Space.hair)
        .background(RoundedRectangle(cornerRadius: Theme.Radius.sm).fill(Color.theme.smallPillFill))
    }
    .padding(.horizontal, Theme.Space.span)
    .padding(.vertical, Theme.Space.bar)
  }

  @ViewBuilder private var formBody: some View {
    switch model.source {
    case .folder: folderBody
    case .clone: WorkspaceCreateCloneForm(model: model)
    }
  }

  private var folderBody: some View {
    VStack(alignment: .leading, spacing: Theme.Space.bar) {
      pathSection
      nameSection
    }
    .padding(.horizontal, Theme.Space.span)
    .padding(.vertical, Theme.Space.bar)
  }

  private var pathSection: some View {
    VStack(alignment: .leading, spacing: Theme.Space.note) {
      workspaceFieldLabel(l10n.string(.wsFieldPath))
      pathField
      if !model.suggestions.isEmpty { suggestionsDropdown }
    }
  }

  private var pathField: some View {
    TextField("", text: pathBinding, selection: $placement[selection: .path])
      .textFieldStyle(.plain)
      .font(Font.theme.code)
      .foregroundStyle(Color.theme.textPrimary)
      .tint(Color.theme.accentPrimary)
      .focused($focus, equals: .path)
      .modifier(FieldChrome(focused: focus == .path))
      .onKeyPress { press in
        switch press.key {
        case .upArrow:
          if press.modifiers.contains(.command) {
            model.jumpHighlight(-1)
          } else {
            model.moveHighlight(-1)
          }
          return .handled
        case .downArrow:
          if press.modifiers.contains(.command) {
            model.jumpHighlight(1)
          } else {
            model.moveHighlight(1)
          }
          return .handled
        default:
          return .ignored
        }
      }
      .onKeyPress(.tab) {
        if model.acceptSuggestion() { return .handled }
        return cycleFocus(forward: true)
      }
      .onKeyPress(.backtab) { cycleFocus(forward: false) }
      .onKeyPress(.escape) {
        if model.dismissSuggestions() { return .handled }
        dismissIfIdle()
        return .handled
      }
      .onSubmit {
        if model.suggestions.isEmpty {
          model.submit()
        } else {
          model.acceptSuggestion()
        }
      }
  }

  private var pathBinding: Binding<String> {
    Binding(get: { model.path }, set: { model.setPath($0) })
  }

  private var suggestionsDropdown: some View {
    GlassPanel(level: .popup) {
      VStack(alignment: .leading, spacing: 0) {
        ScrollViewReader { proxy in
          ScrollView {
            VStack(spacing: 0) {
              ForEach(Array(model.suggestions.enumerated()), id: \.element.id) { entry in
                suggestionRow(index: entry.offset, suggestion: entry.element).id(entry.offset)
              }
            }
          }
          .frame(maxHeight: suggestionCap)
          .fixedSize(horizontal: false, vertical: true)
          .scrollIndicators(.automatic)
          .onChange(of: model.highlighted) { proxy.scrollTo(model.highlighted) }
        }
        divider
        suggestionFooter
      }
    }
  }

  private var suggestionFooter: some View {
    HStack(spacing: Theme.Space.beat) {
      Text(l10n.string(.wsHintMove))
      Text(l10n.string(.wsHintComplete))
      Spacer(minLength: Theme.Space.step)
      Text(
        l10n.plural(
          model.suggestions.count, one: .wsSuggestionCountOne, other: .wsSuggestionCountOther)
      )
      .foregroundStyle(Color.theme.textMuted)
    }
    .font(Font.theme.meta)
    .foregroundStyle(Color.theme.stateIdle)
    .padding(.horizontal, Theme.Space.beat)
    .padding(.vertical, Theme.Space.note)
  }

  private func suggestionRow(index: Int, suggestion: FolderSuggestion) -> some View {
    let selected = index == model.highlighted
    let nameColor = selected ? Color.theme.textPrimary : Color.theme.textSecondary
    return HStack(spacing: Theme.Space.step) {
      Text("▸")
        .font(Font.theme.workspaceName)
        .foregroundStyle(selected ? Color.theme.accentPrimary : Color.theme.stateIdle)
      (Text(suggestion.name).foregroundColor(nameColor)
        + Text("/").foregroundColor(Color.theme.stateIdle))
        .font(Font.theme.workspaceName)
        .lineLimit(1)
        .layoutPriority(1)
      Text((suggestion.fullPath as NSString).abbreviatingWithTildeInPath)
        .font(Font.theme.meta)
        .foregroundStyle(selected ? Color.theme.textMuted : Color.theme.stateIdle)
        .lineLimit(1)
        .truncationMode(.tail)
      Spacer(minLength: Theme.Space.tick)
      if suggestion.isRepo {
        Text("git")
          .font(Font.theme.meta)
          .foregroundStyle(Color.theme.stateDone)
      }
    }
    .padding(.horizontal, Theme.Space.beat)
    .padding(.vertical, 7)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(selected ? Color.theme.selectionFill : Color.clear)
    .contentShape(Rectangle())
    .onTapGesture {
      model.highlighted = index
      model.acceptSuggestion()
    }
  }

  private var nameSection: some View {
    VStack(alignment: .leading, spacing: Theme.Space.note) {
      HStack(spacing: Theme.Space.step) {
        workspaceFieldLabel(l10n.string(.wsFieldName))
        Spacer(minLength: 0)
        WorkspaceNameLinkStatus(model: model, followLabel: l10n.string(.wsFollowPath))
      }
      nameField
    }
  }

  private var nameField: some View {
    TextField("", text: nameBinding)
      .textFieldStyle(.plain)
      .font(Font.theme.code)
      .foregroundStyle(Color.theme.stateDone)
      .tint(Color.theme.accentPrimary)
      .focused($focus, equals: .name)
      .modifier(FieldChrome(focused: focus == .name))
      .onKeyPress(.tab) { cycleFocus(forward: true) }
      .onKeyPress(.backtab) { cycleFocus(forward: false) }
      .onKeyPress(.escape) {
        dismissIfIdle()
        return .handled
      }
      .onSubmit { model.submit() }
  }

  private var nameBinding: Binding<String> {
    Binding(
      get: { model.curName },
      set: { edited in
        guard edited != model.curName else { return }
        model.setName(edited)
      })
  }

  private var footer: some View {
    HStack(spacing: Theme.Space.beat) {
      footerGuide
        .lineLimit(1)
        .truncationMode(.tail)
      Spacer(minLength: Theme.Space.step)
      Button(l10n.string(.commonCancel)) { dismissIfIdle() }
        .buttonStyle(DSSecondaryButtonStyle())
        .disabled(model.isCloning)
      Button(l10n.string(.wsCreateOpen)) { model.submit() }
        .buttonStyle(DSPrimaryButtonStyle())
        .disabled(!model.canCreate || model.isCloning)
    }
    .padding(.horizontal, Theme.Space.span)
    .padding(.vertical, Theme.Space.bar)
  }

  @ViewBuilder private var footerGuide: some View {
    switch model.source {
    case .folder: folderGuide
    case .clone: cloneGuide
    }
  }

  @ViewBuilder private var folderGuide: some View {
    if model.pathExists {
      (Text(l10n.string(.wsCreateGuideLead)).foregroundColor(Color.theme.textMuted)
        + Text(model.curName).foregroundColor(Color.theme.stateDone)
        + Text(" (\((model.path as NSString).abbreviatingWithTildeInPath))")
        .foregroundColor(Color.theme.stateIdle)
        + Text(l10n.string(.wsCreateGuideOpenTail)).foregroundColor(Color.theme.textMuted))
        .font(Font.theme.workspaceName)
    } else {
      Text(l10n.string(.wsFolderMissing))
        .font(Font.theme.workspaceName)
        .foregroundStyle(Color.theme.textMuted)
    }
  }
}

#if DEBUG
  #Preview("WorkspaceCreate — follow + complete") {
    let model = WorkspaceCreateModel(path: "~/github/or")
    model.suggestions = [
      FolderSuggestion(name: "orbe", fullPath: "/Users/me/github/orbe", isRepo: true),
      FolderSuggestion(
        name: "orbe-worktrees", fullPath: "/Users/me/github/orbe-worktrees", isRepo: false),
    ]
    return ZStack {
      BackgroundGlow()
      WorkspaceCreateOverlay(model: model)
    }
    .frame(width: 720, height: 560)
  }

  #Preview("WorkspaceCreate — unlinked") {
    let model = WorkspaceCreateModel(path: "~/github/orbe")
    model.setName("my-workspace")
    return ZStack {
      BackgroundGlow()
      WorkspaceCreateOverlay(model: model)
    }
    .frame(width: 720, height: 560)
  }
#endif
