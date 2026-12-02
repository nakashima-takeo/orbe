import SwiftUI

/// 自由スペースの作成・編集・削除確認を行うビュー内ポップオーバー。
struct BrowserSpacePopover: View {
  enum Mode: Equatable {
    case create
    case edit(spaceId: UUID, confirmingDelete: Bool)
  }

  let mode: Mode
  let session: BrowserSession
  let localization: LocalizationStore
  let canFocusFormInput: () -> Bool
  var onRequestDeleteConfirm: ((UUID) -> Void)?
  let onDismiss: () -> Void
  @Environment(\.chromeFontResolver) private var fontResolver

  private var store: BrowserStore { session.store }

  var body: some View {
    VStack(alignment: .leading, spacing: Theme.Space.step) {
      switch mode {
      case .create:
        formView(editingSpace: nil)
      case .edit(let spaceId, let confirmingDelete):
        if let space = store.space(id: spaceId), space.kind == .free {
          if confirmingDelete {
            deleteConfirmBody(space: space)
          } else {
            formView(editingSpace: space)
          }
        } else {
          Color.clear
            .frame(width: 0, height: 0)
            .onAppear {
              DispatchQueue.main.async { onDismiss() }
            }
        }
      }
    }
    .padding(Theme.Space.beat)
  }

  private func formView(editingSpace: BrowserSpace?) -> some View {
    BrowserSpaceFormBody(
      editingSpace: editingSpace,
      session: session,
      localization: localization,
      canFocusInput: canFocusFormInput,
      onRequestDeleteConfirm: editingSpace == nil ? nil : onRequestDeleteConfirm,
      onDismiss: onDismiss
    )
    .id(editingSpace?.id)
  }

  // MARK: - 削除確認画面

  private func deleteConfirmBody(space: BrowserSpace) -> some View {
    let tabCount = store.tabs(in: space.id).count
    let messageKey: L10nKey =
      tabCount == 1 ? .browserSpaceDeleteMessageOne : .browserSpaceDeleteMessageOther
    return VStack(alignment: .leading, spacing: Theme.Space.step) {
      Text(localization.string(.browserSpaceDeleteTitle))
        .font(Font.theme.browserPopoverTitle)
        .foregroundStyle(Color.theme.textPrimary)
      fontResolver.text(
        localization.format(messageKey, space.name, tabCount),
        base: Theme.Typography.browserSidebarAction
      )
      .font(Font.theme.browserSidebarAction)
      .foregroundStyle(Color.theme.textSecondary)
      .fixedSize(horizontal: false, vertical: true)
      HStack(spacing: Theme.Space.step) {
        Spacer(minLength: 0)
        BrowserPopoverActionButton(
          title: localization.string(.browserActionCancel),
          style: .secondary,
          action: onDismiss)
        BrowserPopoverActionButton(
          title: localization.string(.browserActionDelete),
          style: .danger,
          action: {
            if session.deleteFreeSpace(space.id) {
              onDismiss()
            }
          })
      }
      .padding(.top, Theme.Space.tick)
    }
  }
}

/// 自由スペース作成・編集フォーム本体。親から `.id(editingSpace?.id)` で対象ごとに独立初期化する。
private struct BrowserSpaceFormBody: View {
  let editingSpace: BrowserSpace?
  let session: BrowserSession
  let localization: LocalizationStore
  let canFocusInput: () -> Bool
  let onRequestDeleteConfirm: ((UUID) -> Void)?
  let onDismiss: () -> Void

  @State private var draftName: String
  @State private var draftIcon: BrowserSpaceIcon
  @State private var draftProfileId: UUID?

  private var store: BrowserStore { session.store }
  private static let selectableIcons = BrowserSpaceIcon.allCases.filter { $0 != .local }

  init(
    editingSpace: BrowserSpace?,
    session: BrowserSession,
    localization: LocalizationStore,
    canFocusInput: @escaping () -> Bool,
    onRequestDeleteConfirm: ((UUID) -> Void)?,
    onDismiss: @escaping () -> Void
  ) {
    self.editingSpace = editingSpace
    self.session = session
    self.localization = localization
    self.canFocusInput = canFocusInput
    self.onRequestDeleteConfirm = onRequestDeleteConfirm
    self.onDismiss = onDismiss
    if let editingSpace {
      _draftName = State(initialValue: editingSpace.name)
      _draftIcon = State(initialValue: editingSpace.icon == .local ? .globe : editingSpace.icon)
      _draftProfileId = State(initialValue: editingSpace.profileId)
    } else {
      _draftName = State(initialValue: "")
      _draftIcon = State(initialValue: .globe)
      _draftProfileId = State(
        initialValue: session.store.activeSpace?.profileId ?? session.store.profiles.first?.id)
    }
  }

  var body: some View {
    let resolvedProfileId =
      draftProfileId.flatMap { store.profile(id: $0)?.id } ?? defaultProfileId
    let canSave =
      !draftName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      && resolvedProfileId != nil

    VStack(alignment: .leading, spacing: Theme.Space.step) {
      Text(
        localization.string(
          editingSpace == nil ? .browserSpaceCreateTitle : .browserSpaceEditTitle)
      )
      .font(Font.theme.browserPopoverTitle)
      .foregroundStyle(Color.theme.textPrimary)

      BrowserPopoverTextFieldBox(
        label: localization.string(.browserSpaceNameLabel),
        text: $draftName,
        placeholder: localization.string(.browserSpaceNamePlaceholder),
        focusToken: 1,
        canFocus: canFocusInput,
        onCommit: { _ in save(profileId: resolvedProfileId) },
        onCancel: onDismiss)

      iconPickerSection
      profilePickerSection(selectedId: resolvedProfileId)
      formActionButtons(canSave: canSave, profileId: resolvedProfileId)

      if let editingSpace, let onRequestDeleteConfirm {
        Rectangle()
          .fill(Color.theme.browserBarBorder)
          .frame(height: Theme.Stroke.hairline)
          .padding(.vertical, 2)
        BrowserPopoverMenuRow(
          glyph: BrowserGlyphs.trash,
          title: localization.string(.browserSpaceDeleteAction),
          isDanger: true,
          action: { onRequestDeleteConfirm(editingSpace.id) })
      }
    }
  }

  private var iconPickerSection: some View {
    VStack(alignment: .leading, spacing: Theme.Space.tick) {
      Text(localization.string(.browserSpaceIconLabel))
        .font(Font.theme.browserPopoverSection)
        .foregroundStyle(Color.theme.textMuted)
      HStack(spacing: Theme.Space.tick) {
        ForEach(Self.selectableIcons, id: \.self) { icon in
          iconOption(icon)
        }
        Spacer(minLength: 0)
      }
    }
  }

  private func profilePickerSection(selectedId: UUID?) -> some View {
    VStack(alignment: .leading, spacing: Theme.Space.tick) {
      Text(localization.string(.browserSpaceProfileLabel))
        .font(Font.theme.browserPopoverSection)
        .foregroundStyle(Color.theme.textMuted)
      VStack(spacing: 2) {
        ForEach(store.profiles) { profile in
          BrowserPopoverProfileOptionRow(
            profile: profile,
            isSelected: profile.id == selectedId,
            action: { draftProfileId = profile.id })
        }
      }
    }
  }

  private func formActionButtons(canSave: Bool, profileId: UUID?) -> some View {
    HStack(spacing: Theme.Space.step) {
      Spacer(minLength: 0)
      BrowserPopoverActionButton(
        title: localization.string(.browserActionCancel),
        style: .secondary,
        action: onDismiss)
      BrowserPopoverActionButton(
        title: localization.string(
          editingSpace == nil ? .browserActionCreate : .browserActionSave),
        style: .primary,
        isEnabled: canSave,
        action: { _ = save(profileId: profileId) })
    }
    .padding(.top, 2)
  }

  private func iconOption(_ icon: BrowserSpaceIcon) -> some View {
    let selected = draftIcon == icon
    return BrowserGlyphView(
      glyph: BrowserGlyphs.spaceIcon(icon),
      size: Theme.Layout.browserIconSize,
      color: selected ? Color.theme.textPrimary : Color.theme.textMuted
    )
    .frame(width: 30, height: 28)
    .background(
      RoundedRectangle(cornerRadius: Theme.Layout.browserSidebarRowRadius)
        .fill(selected ? Color.theme.selectionFill : Color.theme.surfaceInk.opacity(0.05))
    )
    .overlay(
      RoundedRectangle(cornerRadius: Theme.Layout.browserSidebarRowRadius)
        .strokeBorder(
          selected
            ? Color.theme.accentPrimary.opacity(Theme.Opacity.browserSidebarSwitcherBorder)
            : .clear,
          lineWidth: Theme.Stroke.hairline)
    )
    .contentShape(Rectangle())
    .onTapGesture { draftIcon = icon }
  }

  private var defaultProfileId: UUID? {
    if let id = editingSpace?.profileId, store.profile(id: id) != nil { return id }
    if let id = store.activeSpace?.profileId, store.profile(id: id) != nil { return id }
    return store.profiles.first?.id
  }

  private func save(profileId: UUID?) -> Bool {
    let trimmed = draftName.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, let profileId, store.profile(id: profileId) != nil else { return false }
    if let editingSpace {
      guard
        session.updateFreeSpace(
          editingSpace.id, name: trimmed, icon: draftIcon, profileId: profileId) != nil
      else { return false }
    } else {
      guard
        let created = session.createFreeSpace(
          name: trimmed, icon: draftIcon, profileId: profileId)
      else { return false }
      _ = session.selectSpace(.free(created.id))
    }
    onDismiss()
    return true
  }
}
