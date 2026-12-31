import SwiftUI

@MainActor @Observable final class CompletionListModel {
  var choices: [CompletionChoice] = []
  var selected = 0
  var query = ""
}

enum CompletionKind: CaseIterable {
  case subcommand
  case argument
  case path
  case option

  static func from(_ type: String?) -> CompletionKind {
    switch type {
    case "option": return .option
    case "subcommand": return .subcommand
    case "file", "folder": return .path
    default: return .argument
    }
  }

  var order: Int {
    switch self {
    case .subcommand: return 0
    case .argument: return 1
    case .path: return 2
    case .option: return 3
    }
  }
}

struct CompletionList: View {
  @Bindable var model: CompletionListModel
  var translucency = ChromeTranslucency()

  private static let rowHeight: CGFloat = 20
  private static let minWidth: CGFloat = 64
  private static let maxWidth: CGFloat = 280
  private static let capHeight: CGFloat = 148
  private static let scrollbarWidth: CGFloat = 3
  private static let fadeHeight: CGFloat = 26

  static func displayOrdered(_ choices: [CompletionChoice]) -> [CompletionChoice] {
    choices.enumerated()
      .sorted { a, b in
        let ka = CompletionKind.from(a.element.type).order
        let kb = CompletionKind.from(b.element.type).order
        return ka != kb ? ka < kb : a.offset < b.offset
      }
      .map(\.element)
  }

  private struct VisibleRow: Identifiable {
    let index: Int
    let choice: CompletionChoice
    var id: Int { index }
  }

  private func panelWidth(for choices: [CompletionChoice]) -> CGFloat {
    let font = Theme.Typography.codeCompact
    let longest =
      choices
      .map { ceil(($0.value as NSString).size(withAttributes: [.font: font]).width) }
      .max() ?? 0
    let fit = longest + 12 + 4 + Self.scrollbarWidth * 2
    return min(max(fit, Self.minWidth), Self.maxWidth)
  }

  var body: some View {
    let choices = model.choices
    let selected = model.selected
    let query = model.query
    let width = panelWidth(for: choices)
    let count = choices.count
    let content = CGFloat(count) * Self.rowHeight
    let viewportHeight = min(content, Self.capHeight)
    let maxScroll = max(0, content - Self.capHeight)
    let selectedBottom = CGFloat(selected + 1) * Self.rowHeight
    let scrollY = min(max(0, selectedBottom + Self.fadeHeight - Self.capHeight), maxScroll)
    let overflow = content > Self.capHeight

    let firstVisible = min(count, max(0, Int(scrollY / Self.rowHeight)))
    let visibleCount = Int(ceil(Self.capHeight / Self.rowHeight)) + 2
    let lastVisible = min(count, firstVisible + visibleCount)
    let slice = choices[firstVisible..<lastVisible]
    let visibleRows = zip(slice.indices, slice).map(VisibleRow.init)
    let sliceOffset = CGFloat(firstVisible) * Self.rowHeight - scrollY

    return GlassPanel(level: .popup, cornerRadius: Theme.Radius.row) {
      VStack(alignment: .leading, spacing: 0) {
        ForEach(visibleRows) { row in
          CompletionRow(
            choice: row.choice, query: query, selected: row.index == selected,
            rowHeight: Self.rowHeight)
        }
      }
      .frame(width: width - 4, alignment: .leading)
      .offset(y: sliceOffset)
      .frame(width: width - 4, height: viewportHeight, alignment: .topLeading)
      .clipped()
      .overlay(alignment: .bottom) {
        if overflow && scrollY < maxScroll {
          LinearGradient(
            colors: [
              Color.theme.bgBase.opacity(0),
              Color.theme.bgBase.opacity(translucency.effectiveOpacity),
            ],
            startPoint: .top, endPoint: .bottom
          )
          .frame(height: Self.fadeHeight)
          .allowsHitTesting(false)
        }
      }
      .overlay(alignment: .trailing) {
        if overflow {
          CompletionScrollbar(
            scrollY: scrollY, maxScroll: maxScroll, content: content, viewport: viewportHeight,
            width: Self.scrollbarWidth)
        }
      }
      .padding(Theme.Space.hair)
    }
    .environment(\.chromeTranslucency, translucency)
  }
}

private struct CompletionScrollbar: View {
  let scrollY: CGFloat
  let maxScroll: CGFloat
  let content: CGFloat
  let viewport: CGFloat
  let width: CGFloat

  var body: some View {
    let inset: CGFloat = 6
    let trackH = max(0, viewport - inset * 2)
    let thumbH = max(16, trackH * viewport / content)
    let thumbY = maxScroll > 0 ? (trackH - thumbH) * scrollY / maxScroll : 0
    ZStack(alignment: .top) {
      RoundedRectangle(cornerRadius: width / 2)
        .fill(Color.theme.surface0)
        .frame(width: width, height: trackH)
      RoundedRectangle(cornerRadius: width / 2)
        .fill(Color.theme.surface2)
        .frame(width: width, height: thumbH)
        .offset(y: thumbY)
    }
    .padding(.vertical, inset)
    .padding(.trailing, width)
    .allowsHitTesting(false)
  }
}

private struct CompletionRow: View {
  let choice: CompletionChoice
  let query: String
  let selected: Bool
  let rowHeight: CGFloat

  var body: some View {
    prefixedValue
      .font(Font.theme.codeCompact)
      .lineLimit(1)
      .padding(.horizontal, Theme.Space.note)
      .frame(height: rowHeight)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(
        RoundedRectangle(cornerRadius: 5)
          .fill(selected ? Color.theme.selectionFill : Color.clear)
      )
  }

  private var prefixedValue: Text {
    let rest = selected ? Color.theme.textPrimary : Color.theme.textSecondary
    guard !query.isEmpty, choice.value.lowercased().hasPrefix(query.lowercased()) else {
      return Text(choice.value).foregroundColor(rest)
    }
    let head = String(choice.value.prefix(query.count))
    let tail = String(choice.value.dropFirst(query.count))
    return Text(head).foregroundColor(Color.theme.accentPrimary)
      + Text(tail).foregroundColor(rest)
  }
}

#if DEBUG
  #Preview("CompletionList") {
    let model = CompletionListModel()
    model.query = "ch"
    model.choices = CompletionList.displayOrdered([
      CompletionChoice(
        value: "checkout", description: "Switch branches / restore files", insertValue: nil,
        type: "subcommand"),
      CompletionChoice(
        value: "cherry-pick", description: "Apply commits", insertValue: nil, type: "subcommand"),
      CompletionChoice(value: "cherry", description: "", insertValue: nil, type: "subcommand"),
      CompletionChoice(value: "switch", description: "", insertValue: nil, type: "subcommand"),
    ])
    model.selected = 0
    return HStack(alignment: .top, spacing: Theme.Space.note) {
      CompletionList(model: model)
      CompletionSideCard(
        name: "git checkout <branch>", kind: .subcommand,
        description: "Switch branches. Recent branches:")
    }
    .padding(Theme.Space.phrase)
    .background(Color.theme.bgBase)
  }
#endif
