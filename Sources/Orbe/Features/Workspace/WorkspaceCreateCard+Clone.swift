import SwiftUI

extension WorkspaceCreateCard {
  var sourceTabs: some View {
    HStack(spacing: Theme.Space.note) {
      sourceTab(.folder, l10n.string(.wsSourceFolder))
      sourceTab(.clone, "git clone")
      Spacer(minLength: 0)
    }
    .padding(.horizontal, Theme.Space.span)
    .padding(.top, Theme.Space.bar)
  }

  func sourceTab(_ source: WorkspaceCreateModel.Source, _ label: String) -> some View {
    let active = model.source == source
    return Button {
      guard model.source != source else { return }
      model.setSource(source)
    } label: {
      Text(label)
        .font(Font.theme.chrome)
        .foregroundStyle(active ? Color.theme.accentPrimary : Color.theme.textMuted)
        .padding(.horizontal, Theme.Space.beat)
        .padding(.vertical, Theme.Space.note)
        .background(
          Capsule().fill(active ? Color.theme.accentPrimary.opacity(0.15) : Color.clear)
        )
        .overlay(
          Capsule()
            .strokeBorder(
              active ? Color.theme.accentPrimary.opacity(0.35) : Color.theme.inputBorder,
              lineWidth: Theme.Stroke.hairline)
        )
    }
    .buttonStyle(.plain)
    .focusable(false)
    .disabled(model.isCloning)
  }

  @ViewBuilder var cloneErrorBanner: some View {
    if let error = model.cloneError {
      Text(error)
        .font(Font.theme.meta)
        .foregroundStyle(Color.theme.danger)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Theme.Space.span)
        .padding(.bottom, Theme.Space.beat)
        .id(WorkspaceCreateBodyAnchor.cloneError)
    }
  }

  var cloneWaiting: some View {
    HStack(spacing: Theme.Space.beat) {
      ProgressView().controlSize(.small)
      Text(l10n.string(.wsCloning))
        .font(Font.theme.label)
        .foregroundStyle(Color.theme.textMuted)
      Spacer(minLength: 0)
    }
    .padding(.horizontal, Theme.Space.span)
    .padding(.vertical, Theme.Space.bar)
  }

  @ViewBuilder var cloneGuide: some View {
    if model.canCreate {
      (Text(l10n.string(.wsCreateGuideLead)).foregroundColor(Color.theme.textMuted)
        + Text(model.curName).foregroundColor(Color.theme.stateDone)
        + Text(" (\(model.cloneFinalDest))").foregroundColor(Color.theme.stateIdle)
        + Text(l10n.string(.wsCloneGuideTail)).foregroundColor(Color.theme.textMuted))
        .font(Font.theme.workspaceName)
    } else {
      Text(l10n.string(.wsCloneEmptyHint))
        .font(Font.theme.workspaceName)
        .foregroundStyle(Color.theme.textMuted)
    }
  }
}

struct WorkspaceCreateCloneForm: View {
  @Bindable var model: WorkspaceCreateModel
  let onRestoreURL: () -> Void
  let onEdit: (WorkspaceCreateBodyAnchor) -> Void
  @Environment(\.localization) private var l10n
  private enum Field { case url, dir, name }
  @FocusState private var focus: Field?
  @State private var placement = FocusPlacement<Field>(order: [.url, .dir, .name])
  @State private var restoringURL = true

  var body: some View {
    VStack(alignment: .leading, spacing: Theme.Space.bar) {
      urlSection.id(WorkspaceCreateBodyAnchor.cloneURL)
      destSection.id(WorkspaceCreateBodyAnchor.cloneDest)
    }
    .padding(.horizontal, Theme.Space.span)
    .padding(.vertical, Theme.Space.bar)
    .onChange(of: model.focusToken, initial: true) {
      DispatchQueue.main.async {
        let alreadyFocused = focus == .url
        if !alreadyFocused { restoringURL = true }
        placement.place(.url, focus: $focus, caretAtEnd: caretAtEnd)
        if alreadyFocused { onRestoreURL() }
      }
    }
    .onChange(of: focus) {
      placement.focusDidChange(to: focus, caretAtEnd: caretAtEnd)
      switch focus {
      case .url where restoringURL: onRestoreURL()
      case .url: onEdit(.cloneURL)
      case .dir, .name: onEdit(.cloneDest)
      case nil: return
      }
      restoringURL = false
    }
    .onChange(of: model.cloneURL) { onEdit(.cloneURL) }
    .onChange(of: model.cloneDir) { onEdit(.cloneDest) }
    .onChange(of: model.name) { onEdit(.cloneDest) }
  }

  private func cycleFocus(forward: Bool) -> KeyPress.Result {
    placement.cycle(forward: forward, focus: $focus, caretAtEnd: caretAtEnd)
    return .handled
  }

  private func caretAtEnd(_ field: Field) -> String? {
    switch field {
    case .url: model.cloneURL
    case .dir: model.cloneDir
    case .name: nil
    }
  }

  private var urlSection: some View {
    VStack(alignment: .leading, spacing: Theme.Space.note) {
      workspaceFieldLabel(l10n.string(.wsFieldRepoURL))
      urlField
    }
  }

  private var urlField: some View {
    TextField("", text: urlBinding, selection: $placement[selection: .url])
      .textFieldStyle(.plain)
      .font(Font.theme.code)
      .foregroundStyle(Color.theme.textPrimary)
      .tint(Color.theme.accentPrimary)
      .focused($focus, equals: .url)
      .imePlaceholder(
        "https://github.com/you/repo.git", showWhenEmpty: model.cloneURL.isEmpty,
        focused: focus == .url, font: Font.theme.code, color: Color.theme.textMuted
      )
      .modifier(FieldChrome(focused: focus == .url))
      .onKeyPress(.tab) { cycleFocus(forward: true) }
      .onKeyPress(.backtab) { cycleFocus(forward: false) }
      .onKeyPress(.escape) {
        dismiss()
        return .handled
      }
      .onSubmit { model.submit() }
  }

  private var destSection: some View {
    VStack(alignment: .leading, spacing: Theme.Space.note) {
      HStack(spacing: Theme.Space.step) {
        workspaceFieldLabel(l10n.string(.wsFieldCloneDest))
        Spacer(minLength: 0)
        WorkspaceNameLinkStatus(model: model, followLabel: l10n.string(.wsFollowURL))
      }
      destField
      Text(l10n.string(.wsCloneDestNote))
        .font(Font.theme.chrome)
        .foregroundStyle(Color.theme.textMuted)
    }
  }

  private var destField: some View {
    HStack(spacing: Theme.Space.step) {
      TextField("", text: dirBinding, selection: $placement[selection: .dir])
        .textFieldStyle(.plain)
        .font(Font.theme.code)
        .foregroundStyle(Color.theme.textPrimary)
        .tint(Color.theme.accentPrimary)
        .focused($focus, equals: .dir)
        .frame(maxWidth: .infinity, alignment: .leading)
        .onKeyPress(.tab) { cycleFocus(forward: true) }
        .onKeyPress(.backtab) { cycleFocus(forward: false) }
        .onKeyPress(.escape) {
          dismiss()
          return .handled
        }
        .onSubmit { model.submit() }
        .modifier(FieldChrome(focused: focus == .dir))
      HStack(spacing: 0) {
        Text("/")
          .font(Font.theme.code)
          .foregroundStyle(Color.theme.stateIdle)
        TextField("", text: nameBinding)
          .textFieldStyle(.plain)
          .font(Font.theme.code)
          .foregroundStyle(Color.theme.stateDone)
          .tint(Color.theme.accentPrimary)
          .focused($focus, equals: .name)
          .fixedSize()
          .onKeyPress(.tab) { cycleFocus(forward: true) }
          .onKeyPress(.backtab) { cycleFocus(forward: false) }
          .onKeyPress(.escape) {
            dismiss()
            return .handled
          }
          .onSubmit { model.submit() }
      }
    }
  }

  private func dismiss() {
    guard !model.isCloning else { return }
    model.onDismiss()
  }

  private var urlBinding: Binding<String> {
    Binding(get: { model.cloneURL }, set: { model.setCloneURL($0) })
  }

  private var dirBinding: Binding<String> {
    Binding(get: { model.cloneDir }, set: { model.setCloneDir($0) })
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

struct WorkspaceNameLinkStatus: View {
  @Bindable var model: WorkspaceCreateModel
  let followLabel: String
  @Environment(\.localization) private var l10n

  var body: some View {
    if model.linked {
      Text(l10n.format(.wsLinkedFollowing, followLabel))
        .font(Font.theme.chrome)
        .foregroundStyle(Color.theme.stateDone)
    } else {
      Button {
        model.relink()
      } label: {
        Text(l10n.string(.wsUnlinkRelink))
          .font(Font.theme.chrome)
          .foregroundStyle(Color.theme.stateWaiting)
          .underline()
      }
      .buttonStyle(.plain)
      .focusable(false)
    }
  }
}

#if DEBUG
  #Preview("WorkspaceCreate — clone") {
    let model = WorkspaceCreateModel(path: "~/github")
    model.setSource(.clone)
    model.setCloneURL("https://github.com/you/repo.git")
    return ZStack {
      BackgroundGlow()
      WorkspaceCreateOverlay(model: model)
    }
    .frame(width: 720, height: 560)
  }

  #Preview("WorkspaceCreate — clone waiting") {
    let model = WorkspaceCreateModel(path: "~")
    model.setSource(.clone)
    model.setCloneURL("https://github.com/you/repo.git")
    model.onClone = { _, _, _ in }
    model.submit()
    return ZStack {
      BackgroundGlow()
      WorkspaceCreateOverlay(model: model)
    }
    .frame(width: 720, height: 560)
  }

  #Preview("WorkspaceCreate — clone failed") {
    let model = WorkspaceCreateModel(path: "~")
    model.setSource(.clone)
    model.setCloneURL("https://github.com/you/repo.git")
    model.onClone = { _, _, done in
      done(.reason("fatal: repository 'https://github.com/you/repo.git' not found"))
    }
    model.submit()
    return ZStack {
      BackgroundGlow()
      WorkspaceCreateOverlay(model: model)
    }
    .frame(width: 720, height: 560)
  }
#endif
