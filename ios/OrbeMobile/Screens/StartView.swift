import SwiftUI

struct StartView: View {
  let start: Mac.Start
  let ref: StartRef

  var body: some View {
    OrbeMarkArea()
    if start.state == .starting {
      CreatingFooter(start: ref)
    } else {
      OpeningForm(target: .retry(ref, in: WorkspaceRef(mac: ref.mac, id: start.workspaceID)))
        .ignoringTapsOnAppear()
    }
  }
}

private struct CreatingFooter: View {
  let start: StartRef

  @Environment(AppState.self) private var state

  var body: some View {
    let isCancelling = state.isInProgress(.cancel(start))
    ScreenFooter {
      OperationFailureLine(operation: .cancel(start))
      HStack(alignment: .top, spacing: 10) {
        StatusGlyph(kind: .working, size: 16).frame(height: 23)
        VStack(alignment: .leading, spacing: 2) {
          Text("worktree を作成中").textStyle(15, line: 23)
          Text("数分かかることがあります。この画面を離れても、作成は続きます。中断すると、作成途中の worktree は削除されます。")
            .textStyle(14, line: 21)
            .foregroundStyle(Palette.textSecondary)
          TextButton(title: isCancelling ? "中断中…" : "中断") { await state.cancel(start) }
            .disabled(isCancelling)
            .padding(.bottom, -10)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      }
    }
  }
}
