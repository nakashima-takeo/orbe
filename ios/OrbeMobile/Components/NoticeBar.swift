import SwiftUI

extension EnvironmentValues {
  @Entry var notice: Notice?
}

extension CGFloat {
  static let noticeAreaHeight: CGFloat = 80
}

extension View {
  func showingNotice() -> some View {
    overlay(alignment: .bottom) { NoticeArea() }
  }
}

private struct NoticeArea: View {
  @Environment(\.notice) private var notice
  @Environment(AppState.self) private var state

  var body: some View {
    ZStack {
      if let notice {
        Group {
          switch notice.kind {
          case .done: NoticeBar(notice: notice)
          case .warning:
            Button(action: state.dismissNotice) { NoticeBar(notice: notice) }
              .buttonStyle(RowButtonStyle())
              .accessibilityHint("知らせを閉じます")
          }
        }
        .id(notice.text)
        .transition(.opacity)
      }
    }
    .animation(.easeOut(duration: 0.2), value: notice)
    .padding(.horizontal, 14)
    .padding(.bottom, 15)
  }
}

private struct NoticeBar: View {
  let notice: Notice

  var body: some View {
    HStack(spacing: 10) {
      switch notice.kind {
      case .done: StatusGlyph(kind: .done, size: 14)
      case .warning: Icon(.warning, size: 16, color: Palette.danger)
      }
      Text(notice.text)
        .textStyle(15, line: 22)
        .foregroundStyle(Palette.text)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    .multilineTextAlignment(.leading)
    .padding(.vertical, 8)
    .padding(.leading, 15)
    .padding(.trailing, 7)
    .frame(minHeight: 50)
    .background {
      RoundedRectangle(cornerRadius: 14, style: .circular)
        .fill(Palette.notice)
        .shadow(color: .black.opacity(0.45), radius: 14, y: 12)
    }
    .overlay {
      RoundedRectangle(cornerRadius: 14, style: .circular)
        .strokeBorder(Palette.line, lineWidth: 1)
    }
    .onAppear { AccessibilityNotification.Announcement(notice.text).post() }
  }
}
