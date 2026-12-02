import AppKit

/// PR のパネルのコミットの列の行の組——古い順のコミットと、GitHub が返さない古い側のコミットがあれば、その数を先頭の
/// 1 行で。
struct PrCommitLayout: Equatable {
  enum Item: Equatable {
    /// 「古いコミット N 件は表示していません」。
    case olderCommits(Int)
    /// コミット。`isFirst` は、PR の最初のコミット（点の上に線を引かない）。
    case commit(GitHubPullRequestContent.Commit, isFirst: Bool)
  }

  static let empty = PrCommitLayout(items: [])

  let items: [Item]

  init(items: [Item]) {
    self.items = items
  }

  /// 中身 `content` のコミット（GitHub の PR のコミットの並び＝古い順）。
  init(_ content: GitHubPullRequestContent) {
    let hidden = content.commitCount - content.commits.count
    var items: [Item] = hidden > 0 ? [.olderCommits(hidden)] : []
    items += content.commits.enumerated().map { offset, commit in
      .commit(commit, isFirst: offset == 0 && hidden <= 0)
    }
    self.items = items
  }
}

/// PR のパネルのコミットの列の源。行は押せず、選べず、焦点も受けない（選べる行の無い源）。コミットの行は 2 段（題と
/// `短い sha · 作者 · 相対の時刻`）で高さ 44、欠けの行は 24。相対の時刻は、描くたびに今の時刻から作る（列を載せる側が 1 分
/// ごとに描き直させる）。
final class PrCommitListSource: RowListSource {
  typealias Selection = Never

  let panel: PrPanel
  /// 行の文言の言語（列を載せる view が環境から写す）。
  var language = Language.systemDefault

  init(panel: PrPanel) {
    self.panel = panel
  }

  var rows: PrCommitLayout { panel.commitLayout }

  func rowCount(in layout: PrCommitLayout) -> Int { layout.items.count }

  func rowHeights(in layout: PrCommitLayout) -> [CGFloat]? {
    layout.items.map {
      switch $0 {
      case .olderCommits: Theme.Layout.editorPrCommitNoteRow
      case .commit: Theme.Layout.editorPrCommitRow
      }
    }
  }

  func makeRowView() -> PrCommitRowView { PrCommitRowView(frame: .zero) }

  func show(_ row: Int, of layout: PrCommitLayout, in view: PrCommitRowView, emoji: NSFont?) {
    view.show(layout.items[row], language: language, emoji: emoji, now: Date())
  }

  func prepareRows(for appearance: NSAppearance) {
    PrCommitRowView.prepare(for: appearance)
  }

  func click(_ row: Int, in layout: PrCommitLayout) {}
}
