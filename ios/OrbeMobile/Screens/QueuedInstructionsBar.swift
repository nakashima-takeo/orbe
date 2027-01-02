import SwiftUI

struct QueuedInstructionsBar: View {
  enum Place {
    case composer, aboveFooter
  }

  let queue: InstructionQueue
  let place: Place

  @Environment(AppState.self) private var state

  private var leading: CGFloat { place == .composer ? 17 : 18 }

  var body: some View {
    Group {
      if queue.isOpen {
        panel {
          heading
          ViewThatFits(in: .vertical) {
            rows
            ScrollView { rows }.scrollIndicatorsFlash(onAppear: true)
          }
          note
        }
      } else {
        ViewThatFits(in: .vertical) {
          panel {
            closedRow
            closedFailure
            note
          }
          panel { closedRow }
          Color.clear.frame(height: 0)
        }
      }
    }
    .ignoringTaps(afterChangeOf: queue)
  }

  private func panel(@ViewBuilder _ content: () -> some View) -> some View {
    VStack(spacing: 0) {
      if place == .aboveFooter { SeparatorLine() }
      content()
      if place == .composer { SeparatorLine() }
    }
    .background(Palette.queue)
  }

  private var heading: some View {
    HStack(spacing: 0) {
      count
      Spacer(minLength: 0)
      link("閉じる", icon: .expand, opening: nil)
    }
    .padding(.leading, leading)
  }

  private var rows: some View {
    VStack(spacing: 0) {
      ForEach(queue.items.enumerated(), id: \.element.id) { index, item in
        SeparatorLine()
        HStack(spacing: 10) {
          Text("\(index + 1)")
            .textStyle(14, line: 21)
            .foregroundStyle(Palette.textMuted)
            .frame(minWidth: 12, alignment: .leading)
          Text(item.text)
            .textStyle(15, line: 22)
            .lineLimit(2)
            .copyable(item.text)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 8)
          CancelQueuedButton(instruction: ref(item))
        }
        .padding(.leading, leading)
        failure(of: ref(item))
      }
    }
  }

  private var closedRow: some View {
    HStack(spacing: 10) {
      count
      if let first = queue.items.first {
        Text(first.text.split(whereSeparator: \.isNewline).joined(separator: " "))
          .textStyle(15, line: 22)
          .foregroundStyle(Palette.textSecondary)
          .lineLimit(1)
          .copyable(first.text)
          .frame(maxWidth: .infinity, alignment: .leading)
        if queue.items.count == 1 {
          CancelQueuedButton(instruction: ref(first)).id(first.id)
        } else {
          link("ほか \(queue.items.count - 1) 件", icon: .expandUp, opening: queue.tab)
        }
      }
    }
    .padding(.leading, leading)
  }

  @ViewBuilder private var closedFailure: some View {
    let failed = queue.items.map(ref).first { state.failure(of: .cancelQueued($0)) != nil }
    if let failed { failure(of: failed) }
  }

  @ViewBuilder private var note: some View {
    if let note = queue.note {
      Text(note)
        .textStyle(13, line: 19)
        .foregroundStyle(Palette.textMuted)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(EdgeInsets(top: -6, leading: leading, bottom: 9, trailing: 14))
    }
  }

  private var count: some View {
    Text("予約 \(queue.items.count)")
      .textStyle(14, line: 21)
      .foregroundStyle(Palette.textMuted)
      .fixedSize()
  }

  // 続けて押すと、2 回目も更新前のボタンに届くことがあるので、何回押しても同じ結果にする。
  private func link(_ title: String, icon: Icon.Drawing, opening tab: TabRef?) -> some View {
    Button {
      state.openQueue = tab
    } label: {
      HStack(spacing: 5) {
        Text(title).textStyle(14, line: 21).fixedSize()
        Icon(icon, size: 12, color: Palette.accentBright)
      }
      .rowLink()
    }
    .buttonStyle(RowButtonStyle())
    .accessibilityExpanded(queue.isOpen)
  }

  private func failure(of instruction: QueuedRef) -> some View {
    OperationFailureLine(operation: .cancelQueued(instruction))
      .padding(.leading, leading - 4)
      .padding(.trailing, 10)
  }

  private func ref(_ item: Mac.QueuedInstruction) -> QueuedRef {
    QueuedRef(tab: queue.tab, id: item.id)
  }
}

private struct CancelQueuedButton: View {
  let instruction: QueuedRef

  @Environment(AppState.self) private var state

  var body: some View {
    let isCancelling = state.isInProgress(.cancelQueued(instruction))
    Button {
      Task { await state.cancel(instruction) }
    } label: {
      Text(isCancelling ? "取り消し中…" : "取り消す")
        .textStyle(14, line: 21)
        .fixedSize()
        .rowLink()
    }
    .buttonStyle(RowButtonStyle())
    .accessibilityLabel(isCancelling ? "取り消し中" : "予約した指示を取り消す")
    .disabled(isCancelling)
  }
}

extension View {
  fileprivate func rowLink() -> some View { modifier(RowLink()) }

  fileprivate func copyable(_ text: String) -> some View {
    contextMenu {
      // Mac から届く予約の文は、先頭の 200 文字まで。
      Button(text.count < 200 ? "コピー" : "先頭の 200 文字をコピー") {
        UIPasteboard.general.string = text
      }
    }
  }
}

private struct RowLink: ViewModifier {
  @Environment(\.isEnabled) private var isEnabled

  func body(content: Content) -> some View {
    content
      .foregroundStyle(isEnabled ? Palette.accentBright : Palette.textMuted)
      .padding(.leading, 8)
      .padding(.trailing, 12)
      .frame(minHeight: 44)
  }
}
