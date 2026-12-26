import SwiftUI

struct HarnessEffortListView: View {
  let content: HarnessEffortListContent
  let selection: HarnessEffortListSelection
  let maxHeight: CGFloat
  var isEnabled = true
  let onHover: (String) -> Void
  let onTap: (String) -> Void
  @State private var listHeight: CGFloat = 0

  var body: some View {
    ScrollViewReader { proxy in
      ScrollView(.vertical) {
        VStack(alignment: .leading, spacing: 1) {
          ForEach(content.rows) { row in
            HarnessEffortListRowView(
              row: row, isSelected: selection.id == row.id, isEnabled: isEnabled
            )
            .id(row.id)
            .onHover { inside in if inside { onHover(row.id) } }
            .onTapGesture { onTap(row.id) }
          }
          if let notice = content.notice {
            HarnessEffortListNoticeView(notice: notice)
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
        if let id = selection.id { proxy.scrollTo(id) }
      }
      .onChange(of: selection.id) { _, id in
        guard let id, selection.modality == .keyboard else { return }
        proxy.scrollTo(id)
      }
    }
  }
}

private struct HarnessEffortListRowView: View {
  let row: HarnessEffortListRow
  let isSelected: Bool
  let isEnabled: Bool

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
    .padding(.horizontal, Theme.Layout.harnessPopoverRowPadX)
    .padding(.vertical, Theme.Layout.harnessPopoverRowPadY)
    .harnessPopoverRowBackground(isSelected: isSelected, isEnabled: isEnabled)
  }
}

private struct HarnessEffortListNoticeView: View {
  let notice: HarnessEffortListContent.Notice

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: Theme.Layout.harnessPopoverRowGap) {
      glyph
        .frame(width: Theme.Layout.harnessPopoverCheckWidth)
      Text(verbatim: message)
        .font(Font.theme.harnessPopoverRowSub)
        .foregroundStyle(isFailure ? Color.theme.danger : Color.theme.textMuted)
        .fixedSize(horizontal: false, vertical: true)
      Spacer(minLength: 0)
    }
    .padding(.horizontal, Theme.Layout.harnessPopoverRowPadX)
    .padding(.vertical, Theme.Layout.harnessPopoverRowPadY)
  }

  @ViewBuilder private var glyph: some View {
    switch notice {
    case .progress: StatusGlyphView(kind: .working, size: 10)
    case .info: Color.clear.frame(height: 0)
    case .failure: MarkGlyph(kind: .warning, width: 11, color: Color.theme.danger)
    }
  }

  private var message: String {
    switch notice {
    case .progress(let text), .info(let text), .failure(let text): text
    }
  }

  private var isFailure: Bool {
    if case .failure = notice { true } else { false }
  }
}
