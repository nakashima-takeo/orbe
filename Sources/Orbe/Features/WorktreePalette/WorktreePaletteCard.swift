import AppKit
import SwiftUI

enum WorktreePaletteFocus: Hashable {
  case field, card
}

struct WorktreePaletteCard: View {
  @Bindable var model: WorktreePaletteModel
  @Environment(\.localization) private var l10n
  let maxHeight: CGFloat
  @FocusState private var focus: WorktreePaletteFocus?
  @State private var chromeHeight: CGFloat = 0

  static let bodyHeight: CGFloat = 422

  private var bodyHeight: CGFloat {
    min(Self.bodyHeight, max(0, maxHeight - chromeHeight))
  }

  private var hasField: Bool { model.mode == .list || model.mode == .basePicker }

  private var isDirectory: Bool {
    if case .directory = model.source { return true }
    return false
  }

  var body: some View {
    GlassPanel(
      level: .popup, cornerRadius: 14, materialOverride: .hudWindow, elevationOverride: .panel
    ) {
      VStack(spacing: 0) {
        header
        divider
        if isDirectory {
          directoryList
        } else {
          HStack(spacing: 0) {
            WorktreePaletteRail(model: model)
            Rectangle().fill(Color.theme.surface1).frame(width: Theme.Stroke.hairline)
            VStack(spacing: 0) { rightPane }
              .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
          }
          .frame(height: bodyHeight)
        }
        divider
        footer
      }
    }
    .frame(maxHeight: maxHeight, alignment: .top)
    .onPreferenceChange(ChromeHeightKey.self) { chromeHeight = $0 }
    .modifier(WorktreePaletteCardKeyCapture(model: model, focus: $focus))
    .simultaneousGesture(TapGesture().onEnded { model.focus() })
    .onChange(of: model.focusToken, initial: true) {
      focus = hasField ? .field : .card
    }
  }

  private var chromeProbe: some View {
    GeometryReader { proxy in
      Color.clear.preference(key: ChromeHeightKey.self, value: proxy.size.height)
    }
  }

  private var divider: some View {
    Rectangle().fill(Color.theme.surface1).frame(height: Theme.Stroke.hairline)
  }

  private var header: some View {
    let gap = Theme.Space.step + Theme.Space.hair
    let interceptsFieldTap = model.mode == .list && model.activePane != .list
    return HStack(spacing: 0) {
      Text("❯")
        .font(Font.theme.title)
        .foregroundStyle(Color.theme.accentPrimary)
        .allowsHitTesting(false)
      queryField
        .frame(maxWidth: hasField ? .infinity : 0)
        .padding(.leading, gap)
        .opacity(hasField ? 1 : 0)
        .allowsHitTesting(hasField && !interceptsFieldTap)
        .overlay {
          if interceptsFieldTap {
            Color.clear.contentShape(Rectangle()).onTapGesture {
              model.focusList()
              model.focus()
            }
          }
        }
      switch model.mode {
      case .list:
        Spacer(minLength: Theme.Space.step)
        openingKeyCap.padding(.leading, gap).allowsHitTesting(false)
      case .basePicker:
        Spacer(minLength: Theme.Space.step)
        Text(l10n.string(.worktreeCleanBack))
          .font(Font.theme.meta)
          .foregroundStyle(Color.theme.textMuted)
          .lineLimit(1)
          .fixedSize()
          .padding(.leading, gap)
      case .clean:
        Text(l10n.string(placeholderKey))
          .font(Font.theme.title)
          .foregroundStyle(Color.theme.textMuted)
          .opacity(Theme.Opacity.disabled)
          .lineLimit(1)
          .frame(maxWidth: .infinity, alignment: .leading)
        openingKeyCap.padding(.leading, gap)
      case .refresh:
        if let refresh = model.refresh { WorktreePaletteRefreshHeader(model: refresh) }
      }
    }
    .padding(.horizontal, Theme.Space.bar)
    .padding(.vertical, Theme.Space.beat)
    .background(
      Color.clear.contentShape(Rectangle()).onTapGesture {
        if model.mode == .list { model.focusList() }
      }
    )
    .background(chromeProbe)
  }

  private var openingKeyCap: some View {
    Text(verbatim: HelpCatalog.key(for: .showWorktreePalette))
      .font(Font.theme.meta)
      .tracking(0.5)
      .foregroundStyle(Color.theme.textMuted)
      .lineLimit(1)
      .fixedSize()
      .padding(.horizontal, Theme.Space.note)
      .padding(.vertical, Theme.Space.hair)
      .background(RoundedRectangle(cornerRadius: Theme.Radius.sm).fill(Color.theme.smallPillFill))
  }

  private var queryField: some View {
    TextField("", text: queryBinding)
      .textFieldStyle(.plain)
      .font(Font.theme.title)
      .foregroundStyle(Color.theme.textPrimary)
      .tint(Color.theme.accentPrimary)
      .focused($focus, equals: .field)
      .imePlaceholder(
        l10n.string(placeholderKey), showWhenEmpty: queryBinding.wrappedValue.isEmpty,
        focused: focus == .field, font: Font.theme.title, color: Color.theme.textMuted
      )
      .onSubmitIgnoringKeyRepeat { model.submit() }
      .onKeyPress { WorktreePaletteFieldKeys.handle(KeyInput($0), model: model) }
      .background(FieldCaretOnReturn(focus: focus, card: .card, field: .field))
  }

  private var queryBinding: Binding<String> {
    if model.mode == .basePicker, let picker = model.basePicker {
      return Binding(get: { picker.query }, set: { picker.query = $0 })
    }
    return Binding(
      get: { model.query },
      set: { edited in
        guard !model.isLocked, edited != model.query else { return }
        model.query = edited
        model.onQueryChanged()
      })
  }

  private var placeholderKey: L10nKey {
    if model.mode == .basePicker { return .worktreePaletteBaseQueryPlaceholder }
    return model.source.repository == nil
      ? .worktreePaletteQueryPlaceholder : .worktreePaletteRepoQueryPlaceholder
  }

  @ViewBuilder private var rightPane: some View {
    switch model.mode {
    case .list:
      if let bar = model.listSummary.chipBar {
        WorktreePaletteChipBarView(
          bar: bar, focusedFilter: model.focusedFilter, isLocked: model.isLocked
        ) { model.toggleFilter($0) }
      }
      list
      WorktreePalettePreview(model: model)
        .contentShape(Rectangle())
        .onTapGesture { model.focusList() }
    case .clean:
      WorktreeCleanList(
        model: model.clean,
        listFocused: model.activePane == .list,
        onSelectFailure: { model.clean.selectFailure(path: $0) },
        onRetryFailure: { model.retryClean(at: $0) },
        onOpenFailure: { model.openCleanFailure(at: $0) }
      )
      .frame(maxHeight: .infinity, alignment: .top)
      .simultaneousGesture(TapGesture().onEnded { model.focusList() })
      if model.clean.phase == .selecting {
        WorktreeCleanPreview(model: model.clean) { choice in
          model.focusList()
          model.clean.chooseBranch(choice)
        }
        .contentShape(Rectangle())
        .simultaneousGesture(TapGesture().onEnded { model.focusList() })
      }
    case .refresh:
      if let refresh = model.refresh {
        WorktreePaletteRefreshList(
          model: refresh, onConfirm: { model.confirmRefresh($0) },
          onHover: { model.hoverRefresh($0) })
      }
    case .basePicker:
      if let picker = model.basePicker {
        WorktreeBasePickerList(model: picker, onConfirm: { model.confirmBasePick(at: $0) })
      }
    }
  }

  private var list: some View {
    ScrollViewReader { proxy in
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 0) {
          if model.hasLoadedOnce {
            let rows = WorktreePaletteListRow.rows(model.visibleSections)
            ForEach(rows) { row in
              switch row {
              case .header(_, let title):
                sectionLabel(title, first: row.id == rows.first?.id)
              case .item(let index, let item): itemRow(index, item)
              }
            }
            gitHubNote
            if let count = model.listSummary.crossCategoryCount {
              WorktreePaletteCrossCategoryHint(count: count) {
                model.selectCategory(.all)
              }
            }
          } else {
            ForEach(WorktreePaletteSkeletonRow.widths.indices, id: \.self) { index in
              WorktreePaletteSkeletonRow(barWidth: WorktreePaletteSkeletonRow.widths[index])
            }
          }
        }
        .padding(6)
      }
      .scrollIndicators(.automatic)
      .onChange(of: model.selected) { scrollToSelection(proxy) }
      .onChange(of: bodyHeight) { scrollToSelection(proxy) }
      .onAppear { scrollToSelection(proxy) }
    }
    .frame(maxHeight: .infinity)
    .contentShape(Rectangle())
    .onTapGesture { model.focusList() }
  }

  private func itemRow(_ index: Int, _ item: WorktreePaletteItem) -> some View {
    WorktreePaletteRow(
      item: item, selected: index == model.selected, listFocused: model.activePane == .list,
      baseName: model.selectedBaseName,
      mainIsOnDefaultBranch: model.source.repository?.mainIsOnDefaultBranch == true,
      onTap: {
        model.focusList()
        model.activate(at: index)
      },
      onHoverEnter: { model.hoverSelect(index) },
      onPickBase: {
        model.focusList()
        model.enterBasePicker(forRowAt: index)
      },
      now: model.openedAt, viewerLogin: model.source.repository?.gitHub.login,
      onOpenInBrowser: {
        if let item = item.gitHubItem { model.openInBrowser(item) }
      }
    )
  }

  @ViewBuilder private var gitHubNote: some View {
    switch model.listSummary.gitHubNote {
    case .loading?:
      ForEach(WorktreePaletteSkeletonRow.widths.indices, id: \.self) { index in
        WorktreePaletteSkeletonRow(barWidth: WorktreePaletteSkeletonRow.widths[index])
      }
    case .some(let note):
      WorktreePaletteEmptyNote(text: note.text(l10n))
    case nil:
      EmptyView()
    }
  }

  private var directoryList: some View {
    VStack(spacing: 0) {
      ForEach(Array(model.items.enumerated()), id: \.offset) { index, item in
        itemRow(index, item)
      }
    }
    .padding(6)
  }

  private func scrollToSelection(_ proxy: ScrollViewProxy) {
    proxy.scrollTo(WorktreePaletteListRow.itemID(model.selected))
  }

  private func sectionLabel(_ title: WorktreePaletteSection.Title, first: Bool) -> some View {
    Text(sectionTitle(title).uppercased())
      .font(Font.theme.sectionLabel)
      .tracking(Theme.Typography.trackingLabel)
      .foregroundStyle(Color.theme.textMuted)
      .padding(.top, first ? 3 : 7)
      .padding(.horizontal, 10)
      .padding(.bottom, 3)
  }

  private func sectionTitle(_ title: WorktreePaletteSection.Title) -> String {
    switch title {
    case .newBranch: "New branch"
    case .branches(let repository): "Branches · \(repository)"
    case .issues: "Issues"
    case .pullRequests: "Pull requests"
    }
  }
}

extension WorktreePaletteCard {
  @ViewBuilder private var footer: some View {
    switch model.mode {
    case .list, .clean:
      WorktreePaletteFooter(model: model)
        .background(chromeProbe)
    case .refresh:
      if let refresh = model.refresh {
        WorktreePaletteRefreshFooter(
          model: refresh, targetName: model.selectedTargetDisplayName(l10n: l10n)
        )
        .background(chromeProbe)
      }
    case .basePicker:
      if let picker = model.basePicker {
        WorktreeBasePickerFooter(model: picker)
          .padding(.horizontal, Theme.Space.bar)
          .padding(.vertical, Theme.Space.step + Theme.Space.hair)
          .background(chromeProbe)
      }
    }
  }
}
