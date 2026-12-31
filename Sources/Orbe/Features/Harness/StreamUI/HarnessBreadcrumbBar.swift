import SwiftUI

struct HarnessBreadcrumbBar: View {
  let crumbs: [HarnessBreadcrumbCrumb]
  let onSelectSession: (String?) -> Void

  @Environment(\.localization) private var localization
  @Environment(\.chromeFontResolver) private var fontResolver
  @State private var hoveredAncestor: AncestorHoverTarget?

  enum AncestorHoverTarget: Hashable {
    case label(String)
    case disambiguationId(String)

    var crumbId: String {
      switch self {
      case .label(let id), .disambiguationId(let id): id
      }
    }
  }

  static func updatedAncestorHover(
    current: AncestorHoverTarget?,
    target: AncestorHoverTarget,
    isHovered: Bool
  ) -> AncestorHoverTarget? {
    if isHovered {
      return target
    }
    return current == target ? nil : current
  }

  struct Collapsed: Equatable {
    let head: HarnessBreadcrumbCrumb
    let hidden: [HarnessBreadcrumbCrumb]
    let tail: [HarnessBreadcrumbCrumb]
  }

  static let minimumCollapsibleCount = 4

  static func collapse(_ crumbs: [HarnessBreadcrumbCrumb], keepsParent: Bool) -> Collapsed? {
    guard crumbs.count >= minimumCollapsibleCount, let head = crumbs.first else { return nil }
    let tailCount = keepsParent ? 2 : 1
    return Collapsed(
      head: head, hidden: Array(crumbs[1..<(crumbs.count - tailCount)]),
      tail: Array(crumbs.suffix(tailCount)))
  }

  static func hiddenMenuTitles(
    _ crumbs: [HarnessBreadcrumbCrumb],
    localization: LocalizationStore
  ) -> [String] {
    crumbs.map { crumb in
      let label = crumb.label.resolve(with: localization)
      if let disambiguationId = crumb.disambiguationId {
        return "\(label) (\(disambiguationId))"
      }
      return label
    }
  }

  var body: some View {
    barContent
      .frame(maxWidth: Theme.Layout.harnessStreamMaxWidth, alignment: .leading)
      .padding(.horizontal, Theme.Layout.harnessStreamPadX)
      .padding(.vertical, Theme.Layout.harnessBreadcrumbPadY)
      .frame(maxWidth: .infinity)
      .overlay(alignment: .bottom) {
        Rectangle()
          .fill(Color.theme.surface1)
          .frame(height: Theme.Stroke.hairline)
      }
      .onChange(of: crumbs) { _, _ in
        hoveredAncestor = nil
      }
  }

  @ViewBuilder
  private var barContent: some View {
    if let withParent = Self.collapse(crumbs, keepsParent: true),
      let headOnly = Self.collapse(crumbs, keepsParent: false)
    {
      ViewThatFits(in: .horizontal) {
        barRow(crumbs.map(Segment.node))
        barRow(segments(withParent))
        barRow(segments(headOnly))
      }
    } else {
      barRow(crumbs.map(Segment.node))
    }
  }

  private enum Segment {
    case node(HarnessBreadcrumbCrumb)
    case hidden([HarnessBreadcrumbCrumb])
  }

  private func segments(_ collapsed: Collapsed) -> [Segment] {
    [.node(collapsed.head), .hidden(collapsed.hidden)] + collapsed.tail.map(Segment.node)
  }

  private func barRow(_ segments: [Segment]) -> some View {
    let modelPair = crumbs.last?.modelPair
    return HStack(spacing: 0) {
      ForEach(Array(segments.enumerated()), id: \.offset) { index, segment in
        if index > 0 {
          Text(verbatim: "/")
            .font(Font.theme.harnessBreadcrumb)
            .foregroundStyle(Color.theme.harnessTextSubtle)
            .fixedSize()
            .padding(.horizontal, Theme.Space.note)
        }
        switch segment {
        case .node(let crumb) where crumb.isCurrent:
          fontResolver.text(
            crumb.label.resolve(with: localization), base: Theme.Typography.harnessBreadcrumbCurrent
          )
          .font(Font.theme.harnessBreadcrumbCurrent)
          .foregroundStyle(Color.theme.textPrimary)
          .lineLimit(1)
          .truncationMode(.tail)
          if let disambiguationId = crumb.disambiguationId {
            disambiguationIdText(disambiguationId, isHovered: false)
          }
        case .node(let crumb) where index == 0:
          HarnessBreadcrumbBackButton(crumb: crumb, onSelect: selectSession)
        case .node(let crumb):
          ancestorChildren(crumb)
        case .hidden(let hidden):
          HarnessBreadcrumbHiddenMenu(crumbs: hidden, onSelect: selectSession)
        }
      }
      Spacer(minLength: modelPair == nil ? 0 : Theme.Space.step)
        .layoutPriority(-1)
      if let pair = modelPair {
        modelPairChildren(pair)
      }
    }
    .lineLimit(1)
  }

  @ViewBuilder
  private func modelPairChildren(_ pair: HarnessModelPairParts) -> some View {
    if let model = pair.model, !model.isEmpty {
      Text(verbatim: model)
        .font(Font.theme.harnessMeta)
        .foregroundStyle(Color.theme.harnessTextSubtle)
        .lineLimit(1)
        .truncationMode(.tail)
      Text(verbatim: "(\(pair.cli))")
        .font(Font(HarnessModelPairView.cliFont(for: Theme.Typography.harnessMeta) as CTFont))
        .foregroundStyle(Color.theme.harnessTextSubtle)
        .lineLimit(1)
        .fixedSize()
        .padding(.leading, Theme.Layout.harnessModelPairGap)
    } else {
      Text(verbatim: pair.cli)
        .font(Font.theme.harnessMeta)
        .foregroundStyle(Color.theme.harnessTextSubtle)
        .lineLimit(1)
        .fixedSize()
    }
    if let effort = pair.effort {
      Text(verbatim: "· \(effort)")
        .font(Font.theme.harnessMeta)
        .foregroundStyle(Color.theme.harnessTextSubtle)
        .lineLimit(1)
        .fixedSize()
        .padding(.leading, Theme.Layout.harnessModelPairGap)
    }
  }

  @ViewBuilder
  private func ancestorChildren(_ crumb: HarnessBreadcrumbCrumb) -> some View {
    let isHovered = hoveredAncestor?.crumbId == crumb.id
    HarnessBreadcrumbAncestorButton(
      crumb: crumb,
      isHovered: isHovered,
      onHoverChange: { setAncestorHover(.label(crumb.id), isHovered: $0) },
      onSelect: selectSession
    )
    if let disambiguationId = crumb.disambiguationId {
      disambiguationIdText(disambiguationId, isHovered: isHovered)
        .padding(.vertical, Theme.Space.hair)
        .contentShape(Rectangle())
        .onHover { setAncestorHover(.disambiguationId(crumb.id), isHovered: $0) }
        .onTapGesture { selectSession(crumb.targetSessionId) }
    }
  }

  private func disambiguationIdText(_ id: String, isHovered: Bool) -> some View {
    Text(verbatim: id)
      .font(Font.theme.harnessMeta)
      .foregroundStyle(isHovered ? Color.theme.textSecondary : Color.theme.harnessTextSubtle)
      .lineLimit(1)
      .fixedSize()
      .padding(.leading, Theme.Space.tick)
  }

  private func setAncestorHover(_ target: AncestorHoverTarget, isHovered: Bool) {
    hoveredAncestor = Self.updatedAncestorHover(
      current: hoveredAncestor, target: target, isHovered: isHovered)
  }

  private func selectSession(_ targetSessionId: String?) {
    hoveredAncestor = nil
    onSelectSession(targetSessionId)
  }
}

private struct HarnessBreadcrumbBackButton: View {
  let crumb: HarnessBreadcrumbCrumb
  let onSelect: (String?) -> Void

  @Environment(\.localization) private var localization
  @Environment(\.chromeFontResolver) private var fontResolver
  @State private var isHovered = false

  var body: some View {
    let color = isHovered ? Color.theme.textPrimary : Color.theme.textSecondary
    Button {
      onSelect(crumb.targetSessionId)
    } label: {
      HStack(spacing: Theme.Space.tick) {
        MarkGlyph(
          kind: .arrowLeft,
          width: Theme.Layout.harnessBreadcrumbBackArrowSize,
          color: color
        )
        fontResolver.text(
          crumb.label.resolve(with: localization), base: Theme.Typography.harnessBreadcrumb
        )
        .font(Font.theme.harnessBreadcrumb)
        .foregroundStyle(color)
      }
      .padding(.vertical, Theme.Space.hair)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .fixedSize()
    .onHover { isHovered = $0 }
  }
}

private struct HarnessBreadcrumbHiddenMenu: View {
  let crumbs: [HarnessBreadcrumbCrumb]
  let onSelect: (String?) -> Void

  @Environment(\.localization) private var localization
  @State private var isHovered = false

  var body: some View {
    let titles = HarnessBreadcrumbBar.hiddenMenuTitles(crumbs, localization: localization)
    Menu {
      ForEach(Array(zip(crumbs, titles)), id: \.0.id) { crumb, title in
        Button {
          onSelect(crumb.targetSessionId)
        } label: {
          Text(verbatim: title)
        }
      }
    } label: {
      Text(verbatim: "…")
        .font(Font.theme.harnessBreadcrumb)
        .foregroundStyle(isHovered ? Color.theme.textPrimary : Color.theme.textMuted)
        .padding(.vertical, Theme.Space.hair)
        .contentShape(Rectangle())
    }
    .menuStyle(.button)
    .buttonStyle(.plain)
    .menuIndicator(.hidden)
    .fixedSize()
    .onHover { isHovered = $0 }
    .help(localization.string(.harnessBreadcrumbHiddenAncestors))
    .accessibilityLabel(localization.string(.harnessBreadcrumbHiddenAncestors))
  }
}

private struct HarnessBreadcrumbAncestorButton: View {
  let crumb: HarnessBreadcrumbCrumb
  let isHovered: Bool
  let onHoverChange: (Bool) -> Void
  let onSelect: (String?) -> Void

  @Environment(\.localization) private var localization
  @Environment(\.chromeFontResolver) private var fontResolver

  var body: some View {
    Button {
      onSelect(crumb.targetSessionId)
    } label: {
      fontResolver.text(
        crumb.label.resolve(with: localization), base: Theme.Typography.harnessBreadcrumb
      )
      .font(Font.theme.harnessBreadcrumb)
      .foregroundStyle(isHovered ? Color.theme.textPrimary : Color.theme.textMuted)
      .lineLimit(1)
      .truncationMode(.tail)
      .padding(.vertical, Theme.Space.hair)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .onHover(perform: onHoverChange)
  }
}
