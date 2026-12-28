import SwiftUI

struct HarnessEffortListView: View {
  let content: HarnessEffortListContent
  let selection: HarnessEffortListSelection
  let maxHeight: CGFloat
  var isEnabled = true
  let onHover: (String) -> Void
  let onTap: (String) -> Void
  @State private var listHeight: CGFloat = 0

  private var shownSelectionId: String? { isEnabled ? selection.id : nil }

  var body: some View {
    ScrollViewReader { proxy in
      ScrollView(.vertical) {
        VStack(alignment: .leading, spacing: 1) {
          ForEach(content.rows) { row in
            HarnessEffortRowContent(row: row, isSelected: shownSelectionId == row.id)
              .padding(.horizontal, Theme.Layout.harnessPopoverRowPadX)
              .padding(.vertical, Theme.Layout.harnessPopoverRowPadY)
              .harnessPopoverRowBackground(
                isSelected: shownSelectionId == row.id, isEnabled: isEnabled
              )
              .id(row.id)
              .onHover { inside in if inside { onHover(row.id) } }
              .onTapGesture { onTap(row.id) }
          }
          if let notice = content.notice {
            HarnessEffortNoticeContent(notice: notice)
              .padding(.horizontal, Theme.Layout.harnessPopoverRowPadX)
              .padding(.vertical, Theme.Layout.harnessPopoverRowPadY)
          }
        }
        .padding(Theme.Layout.harnessPopoverListPad)
        .onGeometryChange(for: CGFloat.self) {
          $0.size.height
        } action: {
          listHeight = $0
        }
      }
      .scrollIndicators(.automatic)
      .frame(height: min(listHeight, Theme.Layout.harnessPopoverListMaxHeight, max(0, maxHeight)))
      .onAppear {
        if let id = shownSelectionId { proxy.scrollTo(id) }
      }
      .onChange(of: shownSelectionId) { _, id in
        guard let id, selection.modality == .keyboard else { return }
        proxy.scrollTo(id)
      }
    }
  }
}

struct HarnessEffortRowContent: View {
  let row: HarnessEffortListRow
  let isSelected: Bool

  var body: some View {
    HStack(alignment: .top, spacing: Theme.Layout.harnessPopoverRowGap) {
      HarnessPopoverCheckSlot(isChecked: row.isCurrent)
        .frame(height: Theme.Layout.harnessEffortRowLineHeight)
      VStack(alignment: .leading, spacing: 1) {
        HStack(spacing: Theme.Layout.harnessPopoverRowGap) {
          Text(verbatim: row.label)
            .font(
              row.value == nil ? Font.theme.harnessPopoverRow : Font.theme.harnessPopoverRowMono
            )
            .foregroundStyle(
              isSelected || row.isCurrent ? Color.theme.textPrimary : Color.theme.textSecondary
            )
            .truncationMode(.tail)
          Spacer(minLength: 0)
          if let note = row.note {
            Text(verbatim: note)
              .font(Font.theme.harnessPopoverRowSub)
              .foregroundStyle(Color.theme.textMuted)
              .fixedSize()
          }
        }
        .lineLimit(1)
        .frame(height: Theme.Layout.harnessEffortRowLineHeight)
        if let detail = row.detail {
          Text(verbatim: detail)
            .font(Font.theme.harnessPopoverRowSub)
            .foregroundStyle(Color.theme.textMuted)
            .fixedSize(horizontal: false, vertical: true)
        }
      }
    }
  }
}

struct HarnessEffortNoticeContent: View {
  let notice: HarnessEffortListContent.Notice

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: Theme.Layout.harnessPopoverRowGap) {
      glyph
        .frame(width: Theme.Layout.harnessPopoverCheckWidth)
      Text(verbatim: notice.text)
        .font(Font.theme.harnessPopoverRowSub)
        .foregroundStyle(isFailure ? Color.theme.danger : Color.theme.textMuted)
        .fixedSize(horizontal: false, vertical: true)
      Spacer(minLength: 0)
    }
  }

  @ViewBuilder private var glyph: some View {
    switch notice {
    case .progress: StatusGlyphView(kind: .working, size: 10)
    case .info: Color.clear.frame(height: 0)
    case .failure: MarkGlyph(kind: .warning, width: 11, color: Color.theme.danger)
    }
  }

  private var isFailure: Bool {
    if case .failure = notice { true } else { false }
  }
}
