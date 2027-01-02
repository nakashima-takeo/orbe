import SwiftUI

struct InstructionFooter: View {
  let input: InstructionInput
  let queue: InstructionQueue?

  @Environment(AppState.self) private var state
  @FocusState private var isWriting: Bool

  var body: some View {
    let tab = input.tab
    VStack(spacing: 0) {
      OutageNote()
      if let note = input.note {
        Text(note)
          .textStyle(14, line: 21)
          .foregroundStyle(Palette.textSecondary)
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.horizontal, 4)
          .padding(.bottom, input.dismissing == nil ? 10 : 0)
      }
      if let dismissing = input.dismissing {
        DismissButton(title: "案内を閉じる", start: dismissing)
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.horizontal, 4)
        OperationFailureLine(operation: .dismiss(dismissing))
      }
      OperationFailureLine(operation: .instruct(tab))
      Composer(
        placeholder: input.isQueued ? "次の指示を予約入力…" : "続けて指示を入力…",
        text: Bindable(state)[instruction: tab].text, isSending: state.isSending(.instruct(tab)),
        canSend: input.canSend, sendLabel: input.isQueued ? "予約へ送信" : "送信", focus: $isWriting,
        header: queue.map { QueuedInstructionsBar(queue: $0, place: .composer) },
        leading: {
          if input.canChooseAnswer {
            TextButton(title: "回答を選択") { state.chooseAnswer() }
          }
        },
        send: {
          isWriting = false
          await state.instruct(tab)
        })
    }
    .padding(.horizontal, 14)
    .ignoringTapsOnAppear()
    .onChange(of: isWriting) {
      if isWriting { state.startWriting(in: tab) } else { state.closeKeyboard(in: tab) }
    }
    .onChange(of: queue?.isOpen == true) { _, isOpen in
      if isOpen { isWriting = false }
    }
  }
}
