import SwiftUI

struct StartView: View {
  let start: Mac.Start

  var body: some View {
    OrbeMarkArea()
    ScreenFooter {
      HStack(alignment: .top, spacing: 10) {
        StatusGlyph(kind: .working, size: 16).frame(height: 23)
        VStack(alignment: .leading, spacing: 0) {
          Text("worktree を作成中").textStyle(15, line: 23)
          Text("数分かかることがあります。この画面を離れても、作成は続きます。中断すると、作成途中の worktree は削除されます。")
            .textStyle(14, line: 21)
            .foregroundStyle(Palette.textSecondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      }
    }
  }
}
