import SwiftUI

struct HelpOverlay: View {
  @Bindable var model: HelpModel

  private let cardWidth: CGFloat = 760
  private let cardHeight: CGFloat = 656
  private let floorWidth: CGFloat = 608
  private let floorHeight: CGFloat = 540

  var body: some View {
    GeometryReader { geo in
      let availWidth = max(1, geo.size.width - Theme.Space.bar * 2)
      let availHeight = max(1, geo.size.height - Theme.Space.bar * 2)
      let width = max(floorWidth, min(cardWidth, availWidth))
      let height = max(floorHeight, min(cardHeight, availHeight))
      let scale = min(1, availWidth / width, availHeight / height)
      ZStack {
        Scrim(strength: .help)
          .contentShape(Rectangle())
          .onTapGesture { model.onDismiss() }
        HelpCard(model: model)
          .frame(width: width, height: height)
          .scaleEffect(scale)
          .frame(width: width * scale, height: height * scale)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    .ignoresSafeArea()
  }
}

struct HelpInk {
  let dark: Bool

  func border(_ alpha: CGFloat) -> Color {
    Color.theme.borderInk.opacity(dark ? alpha : alpha + 0.04)
  }

  func surface(_ alpha: CGFloat) -> Color {
    Color.theme.surfaceInk.opacity(dark ? alpha : alpha + 0.02)
  }
}

struct HelpCard: View {
  @Bindable var model: HelpModel
  @Environment(\.localization) private var l10n
  @Environment(\.colorScheme) private var scheme
  @FocusState private var fieldFocused: Bool

  private let sidebarWidth: CGFloat = 168

  private var ink: HelpInk { HelpInk(dark: scheme == .dark) }

  static let version: String = {
    guard Bundle.main.bundleIdentifier?.hasPrefix("dev.orbe") == true,
      let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String
    else { return "dev" }
    return v
  }()

  var body: some View {
    GlassPanel(level: .help) {
      VStack(spacing: 0) {
        header
        ink.border(0.08).frame(height: Theme.Stroke.hairline)
        HStack(spacing: 0) {
          sidebar
          ink.border(0.08).frame(width: Theme.Stroke.hairline)
          content
        }
        .frame(maxHeight: .infinity)
        ink.border(0.06).frame(height: Theme.Stroke.hairline)
        HelpKeyboardView(model: model, ink: ink)
        ink.border(0.08).frame(height: Theme.Stroke.hairline)
        footer
      }
    }
    .simultaneousGesture(TapGesture().onEnded { model.focus() })
    .onChange(of: model.focusToken, initial: true) { fieldFocused = true }
    .onChange(of: model.pressed) { model.syncPressedMatch(l10n) }
  }

  private var footer: some View {
    HStack(spacing: 14) {
      Text(l10n.string(.helpFooterType))
      HStack(spacing: Theme.Space.tick) {
        Text("esc").foregroundStyle(Color.theme.textPrimary)
        Text(l10n.string(.helpFooterEscClose))
      }
      Spacer(minLength: Theme.Space.step)
      Text("orbe \(Self.version)").opacity(0.6)
    }
    .font(Font.theme.helpSection)
    .foregroundStyle(Color.theme.textMuted)
    .padding(.horizontal, Theme.Space.bar)
    .padding(.vertical, 9)
  }

  private var header: some View {
    HStack(spacing: 10) {
      Text("❯")
        .font(Font.theme.helpTitle)
        .foregroundStyle(Color.theme.accentPrimary)
      queryField
      if let fkey = model.fkey {
        keyFilterChip(fkey)
      }
      if !model.isTopView {
        Text(l10n.plural(hitCount, one: .helpHitCountOne, other: .helpHitCountOther))
          .font(Font.theme.meta)
          .foregroundStyle(Color.theme.textMuted)
      }
      Text("⌘H")
        .font(Font.theme.meta)
        .tracking(Theme.Typography.trackingKey)
        .foregroundStyle(Color.theme.textMuted)
        .padding(.trailing, -Theme.Typography.trackingKey)
        .padding(.horizontal, Theme.Space.step)
        .padding(.vertical, Theme.Space.hair)
        .background(
          RoundedRectangle(cornerRadius: Theme.Radius.sm).fill(ink.surface(0.04)))
    }
    .padding(.horizontal, Theme.Space.bar)
    .padding(.vertical, Theme.Space.beat)
  }

  private func keyFilterChip(_ fkey: String) -> some View {
    HStack(spacing: 5) {
      Text(l10n.format(.helpKeyFilterChip, HelpCatalog.symbol(for: fkey)))
      Text("×").opacity(0.7)
    }
    .font(Font.theme.meta)
    .foregroundStyle(Color.theme.accentBright)
    .lineLimit(1)
    .fixedSize()
    .padding(.horizontal, 9)
    .frame(height: 18)
    .background(Capsule().fill(Color.theme.accentPrimary.opacity(0.16)))
    .overlay(
      Capsule().strokeBorder(
        Color.theme.accentPrimary.opacity(0.4), lineWidth: Theme.Stroke.hairline)
    )
    .contentShape(Capsule())
    .onTapGesture { model.fkey = nil }
  }

  private var queryField: some View {
    TextField("", text: $model.query)
      .textFieldStyle(.plain)
      .font(Font.theme.helpTitle)
      .foregroundStyle(Color.theme.textPrimary)
      .tint(Color.theme.accentPrimary)
      .focused($fieldFocused)
      .imePlaceholder(
        l10n.string(.helpSearchPlaceholder), showWhenEmpty: model.query.isEmpty,
        focused: fieldFocused, font: Font.theme.helpTitle, color: Color.theme.textMuted
      )
      .frame(maxWidth: .infinity)
      .onKeyPress(.escape) {
        model.onDismiss()
        return .handled
      }
  }

  private var hitCount: Int {
    model.filteredGroups(l10n).reduce(0) { $0 + $1.rows.count }
  }

  private struct SidebarItem: Identifiable {
    let category: HelpModel.Category
    let name: String
    let count: String
    var id: HelpModel.Category { category }
  }

  private var sidebarItems: [SidebarItem] {
    [
      SidebarItem(category: .top, name: l10n.string(.helpCatBasics), count: ""),
      SidebarItem(
        category: .all, name: l10n.string(.helpCatAllShortcuts),
        count: "\(HelpCatalog.totalCount)"),
    ]
      + HelpCatalog.all.map {
        SidebarItem(
          category: .group($0.title), name: l10n.string($0.title), count: "\($0.rows.count)")
      }
  }

  private var sidebar: some View {
    VStack(alignment: .leading, spacing: Theme.Space.hair) {
      ForEach(sidebarItems) { item in
        HelpSidebarRow(
          name: item.name, count: item.count, selected: model.category == item.category,
          action: { model.category = item.category })
      }
      Spacer(minLength: 0)
      Text("orbe \(Self.version)")
        .font(Font.theme.meta)
        .foregroundStyle(Color.theme.textMuted)
        .opacity(0.6)
        .padding(.horizontal, 10)
        .padding(.vertical, Theme.Space.note)
    }
    .padding(.vertical, 10)
    .padding(.horizontal, Theme.Space.step)
    .frame(width: sidebarWidth, alignment: .topLeading)
  }

  private var content: some View {
    ScrollViewReader { proxy in
      ScrollView {
        VStack(alignment: .leading, spacing: 0) {
          if model.isTopView {
            HelpTopView(model: model, ink: ink)
          } else {
            HelpListView(model: model, ink: ink)
          }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .padding(.top, Theme.Space.note)
        .padding(.horizontal, 18)
        .padding(.bottom, Theme.Space.beat)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .onChange(of: model.revealRowID) { _, id in
        guard let id else { return }
        DispatchQueue.main.async {
          withAnimation(.linear(duration: Theme.Motion.quick)) {
            proxy.scrollTo(id, anchor: .center)
          }
        }
      }
    }
  }
}

private struct HelpSidebarRow: View {
  let name: String
  let count: String
  let selected: Bool
  let action: () -> Void
  @State private var hovering = false

  var body: some View {
    HStack(spacing: Theme.Space.note) {
      Text(name)
        .font(Font.theme.helpSidebarItem)
        .foregroundStyle(selected ? Color.theme.textPrimary : Color.theme.textMuted)
        .lineLimit(2)
        .frame(maxWidth: .infinity, alignment: .leading)
      Text(count)
        .font(Font.theme.helpCount)
        .foregroundStyle(Color.theme.textMuted)
    }
    .padding(.horizontal, 10)
    .padding(.vertical, Theme.Space.note)
    .background(
      RoundedRectangle(cornerRadius: 7)
        .fill(
          selected
            ? Color.theme.accentPrimary.opacity(0.14)
            : hovering ? Color.theme.accentPrimary.opacity(0.1) : Color.clear)
    )
    .contentShape(RoundedRectangle(cornerRadius: 7))
    .onTapGesture(perform: action)
    .onHover { hovering = $0 }
  }
}

#if DEBUG
  private func helpPreview(_ configure: (HelpModel) -> Void = { _ in }) -> some View {
    let model = HelpModel()
    configure(model)
    return ZStack {
      BackgroundGlow()
      HelpOverlay(model: model)
    }
    .frame(width: 920, height: 720)
  }

  #Preview("Help — top") {
    helpPreview()
  }

  #Preview("Help — list (all)") {
    helpPreview { $0.category = .all }
  }

  #Preview("Help — search") {
    helpPreview { $0.query = "タブ" }
  }

  #Preview("Help — keyboard lit") {
    helpPreview { model in
      model.fkey = "t"
      model.pressed = ["cmd", "shift"]
    }
  }

  #Preview("Help — pressed match") {
    helpPreview { model in
      model.pressed = ["cmd", "r"]
      model.syncPressedMatch(LocalizationStore(language: .ja))
    }
  }
#endif
