import SwiftUI

struct WorkspaceCreateOverlay: View {
  @Bindable var model: WorkspaceCreateModel
  @State private var chromeHeight: CGFloat = 0

  var body: some View {
    GeometryReader { geo in
      let layout = PaletteOverlay.layout(windowHeight: geo.size.height, chromeHeight: chromeHeight)
      ZStack(alignment: .top) {
        Scrim(strength: .normal)
          .contentShape(Rectangle())
          .onTapGesture { if !model.isCloning { model.onDismiss() } }
        WorkspaceCreateCard(model: model, maxHeight: layout.maxHeight)
          .frame(width: min(PaletteOverlay.cardWidth, geo.size.width - Theme.Space.bar * 2))
          .padding(.top, layout.top)
          .frame(maxWidth: .infinity, alignment: .top)
      }
    }
    .ignoresSafeArea()
    .onPreferenceChange(ChromeHeightKey.self) { chromeHeight = $0 }
  }
}

enum WorkspaceCreateBodyAnchor: Hashable {
  case path, suggestions, name, cloneURL, cloneDest, cloneError
}

struct WorkspaceCreateCard: View {
  @Bindable var model: WorkspaceCreateModel
  let maxHeight: CGFloat
  @Environment(\.localization) var l10n
  @State private var chromeHeight: CGFloat = 0
  @State private var labeledPathHeight: CGFloat = 0
  @State var suggestionFooterHeight: CGFloat = 0
  @State private var scrollTarget: WorkspaceCreateBodyAnchor = .path
  @State private var scrollToken = 0
  private enum Focus { case header, path, name }
  @FocusState private var focus: Focus?
  @State private var placement = FocusPlacement<Focus>(order: [.path, .name])

  static func bodyMaxHeight(maxHeight: CGFloat, chromeHeight: CGFloat) -> CGFloat {
    max(0, maxHeight - chromeHeight)
  }

  var bodyMaxHeight: CGFloat {
    Self.bodyMaxHeight(maxHeight: maxHeight, chromeHeight: chromeHeight)
  }

  private var bodyVisible: Bool { bodyMaxHeight > maxHeight.ulp }

  var body: some View {
    GlassPanel(level: .panel) {
      VStack(alignment: .leading, spacing: 0) {
        VStack(alignment: .leading, spacing: 0) {
          header
            .focusable(!bodyVisible)
            .focusEffectDisabled()
            .focused($focus, equals: .header)
            .onKeyPress(.escape) {
              dismissIfIdle()
              return .handled
            }
          divider
        }
        .background(chromeProbe)
        if bodyVisible { scrollableBody }
        VStack(alignment: .leading, spacing: 0) {
          divider
          footer
        }
        .background(chromeProbe)
      }
      .fixedSize(horizontal: false, vertical: true)
    }
    .frame(maxHeight: maxHeight, alignment: .top)
    .onPreferenceChange(ChromeHeightKey.self) { chromeHeight = $0 }
    .onChange(of: model.focusToken, initial: true) {
      DispatchQueue.main.async { applyFocus() }
    }
    .onChange(of: bodyVisible) {
      DispatchQueue.main.async { applyFocus() }
    }
    .onChange(of: focus) {
      placement.focusDidChange(to: focus, caretAtEnd: caretAtEnd)
      switch focus {
      case .path: requestScroll(.path)
      case .name: requestScroll(.name)
      case .header, nil: break
      }
    }
    .onChange(of: model.cloneError, initial: true) {
      if model.cloneError != nil { requestScroll(.cloneError) }
    }
  }

  private var chromeProbe: some View {
    GeometryReader { proxy in
      Color.clear.preference(key: ChromeHeightKey.self, value: proxy.size.height)
    }
  }

  private struct BodyScrollState: Equatable {
    let token: Int
    let height: CGFloat
    let pathHeight: CGFloat
    let footerHeight: CGFloat
  }

  private var scrollableBody: some View {
    ScrollViewReader { proxy in
      let state = BodyScrollState(
        token: scrollToken, height: bodyMaxHeight,
        pathHeight: labeledPathHeight, footerHeight: suggestionFooterHeight)
      ScrollView {
        VStack(alignment: .leading, spacing: 0) {
          sourceTabs
          switch model.source {
          case .folder: folderBody
          case .clone:
            if model.isCloning {
              cloneWaiting
            } else {
              WorkspaceCreateCloneForm(
                model: model, onRestoreURL: restoreCloneScroll, onEdit: requestScroll)
              cloneErrorBanner
            }
          }
        }
      }
      .frame(maxHeight: bodyMaxHeight)
      .fixedSize(horizontal: false, vertical: true)
      .clipped()
      .scrollIndicators(.automatic)
      .onChange(of: state, initial: true) { scrollBody(proxy) }
    }
  }

  private func requestScroll(_ target: WorkspaceCreateBodyAnchor) {
    scrollTarget = target
    scrollToken &+= 1
  }

  private func restoreCloneScroll() {
    requestScroll(scrollTarget == .cloneError && model.cloneError != nil ? .cloneError : .cloneURL)
  }

  private func scrollBody(_ proxy: ScrollViewProxy) {
    guard !model.isCloning else { return }
    switch scrollTarget {
    case .suggestions where suggestionLayout != nil:
      proxy.scrollTo(scrollTarget)
    case .path, .suggestions:
      if bodyMaxHeight < labeledPathHeight {
        proxy.scrollTo(Focus.path, anchor: .center)
      } else {
        proxy.scrollTo(WorkspaceCreateBodyAnchor.path, anchor: suggestionLayout == nil ? nil : .top)
      }
    case .cloneError:
      proxy.scrollTo(scrollTarget, anchor: .bottom)
    case .name:
      proxy.scrollTo(scrollTarget, anchor: .center)
    case .cloneURL, .cloneDest:
      proxy.scrollTo(scrollTarget)
    }
  }

  private func applyFocus() {
    if !bodyVisible {
      focus = .header
    } else if model.source == .folder {
      placement.place(.path, focus: $focus, caretAtEnd: caretAtEnd)
    }
  }

  private func cycleFocus(forward: Bool) -> KeyPress.Result {
    placement.cycle(forward: forward, focus: $focus, caretAtEnd: caretAtEnd)
    return .handled
  }

  private func caretAtEnd(_ field: Focus) -> String? {
    switch field {
    case .path: model.path
    case .header, .name: nil
    }
  }

  private func dismissIfIdle() {
    guard !model.isCloning else { return }
    model.onDismiss()
  }

  var divider: some View {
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
      VStack(alignment: .leading, spacing: Theme.Space.note) {
        workspaceFieldLabel(l10n.string(.wsFieldPath))
        pathField.id(Focus.path)
      }
      .id(WorkspaceCreateBodyAnchor.path)
      .onGeometryChange(for: CGFloat.self, of: \.size.height) { labeledPathHeight = $0 }
      if let layout = suggestionLayout {
        suggestionsDropdown(layout, scrollToken: scrollToken)
          .id(WorkspaceCreateBodyAnchor.suggestions)
      }
    }
    .onChange(of: model.path) { requestScroll(.path) }
    .onChange(of: model.suggestions.isEmpty) {
      if focus == .path { requestScroll(.path) }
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
      .onKeyPress(keys: [.upArrow, .downArrow]) { press in
        guard suggestionLayout != nil else { return .ignored }
        let direction = press.key == .upArrow ? -1 : 1
        if press.modifiers.contains(.command) {
          model.jumpHighlight(direction)
        } else {
          model.moveHighlight(direction)
        }
        requestScroll(.suggestions)
        return .handled
      }
      .onKeyPress(.tab) {
        if suggestionLayout != nil, model.acceptSuggestion() { return .handled }
        return cycleFocus(forward: true)
      }
      .onKeyPress(.backtab) { cycleFocus(forward: false) }
      .onKeyPress(.escape) {
        if suggestionLayout != nil, model.dismissSuggestions() { return .handled }
        dismissIfIdle()
        return .handled
      }
      .onSubmit {
        if suggestionLayout != nil {
          model.acceptSuggestion()
        } else {
          model.submit()
        }
      }
  }

  private var pathBinding: Binding<String> {
    Binding(get: { model.path }, set: { model.setPath($0) })
  }

  private var nameSection: some View {
    VStack(alignment: .leading, spacing: Theme.Space.note) {
      HStack(spacing: Theme.Space.step) {
        workspaceFieldLabel(l10n.string(.wsFieldName))
        Spacer(minLength: 0)
        WorkspaceNameLinkStatus(model: model, followLabel: l10n.string(.wsFollowPath))
      }
      nameField.id(WorkspaceCreateBodyAnchor.name)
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
}

private extension WorkspaceCreateCard {
  var footer: some View {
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

  @ViewBuilder var footerGuide: some View {
    switch model.source {
    case .folder: folderGuide
    case .clone: cloneGuide
    }
  }

  @ViewBuilder var folderGuide: some View {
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
