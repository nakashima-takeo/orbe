import AppKit

/// ソース管理の行だけが使う色（行に共通の色は `RowColors`）。外観ごとに 1 度だけ解いて使い回す。
struct ScmRowColors {
  let icon: CGColor
  /// ステージ済みの件数のバッジの字（`accentBright`）。
  let accent: CGColor
  /// 行の中のボタンの押せない字（muted .35。タブの行のツール `ScmToolButton` と同じ）。
  let buttonDisabled: CGColor
  /// 点の輪と中抜きの点の地（`bgBase`）。
  let ground: CGColor
  /// 区分の見出しとファイルの行のホバーの地（ink .045）。
  let rowHover: CGColor
  /// 区分の見出しの一括操作（ink .11）とファイルの行のボタン（ink .12）のホバーの地。
  let bulkHover: CGColor
  let buttonHover: CGColor
  /// 件数のバッジの地（変更は ink .08、ステージ済みはアクセント .22）。
  let count: CGColor
  let stagedCount: CGColor
  let graphLine: CGColor
  let localRefGround: CGColor
  let localRefBorder: CGColor
  let remoteRefGround: CGColor
  let remoteRefBorder: CGColor
  private let badges: [GitStatus.Badge: CGColor]

  @MainActor private static let resolved = PerAppearance { ScmRowColors() }

  @MainActor static func of(_ appearance: NSAppearance) -> ScmRowColors { resolved(appearance) }

  private init() {
    icon = Theme.Color.editorIcon.cgColor
    accent = Theme.Color.accentBright.cgColor
    buttonDisabled = Theme.Color.editorMuted.withAlphaComponent(0.35).cgColor
    ground = Theme.Color.bgBase.cgColor
    rowHover = EditorStyle.fill(Theme.Opacity.editorTreeHover).cgColor
    bulkHover = EditorStyle.fill(0.11).cgColor
    buttonHover = EditorStyle.fill(0.12).cgColor
    count = EditorStyle.fill(0.08).cgColor
    stagedCount = Theme.Color.accentPrimary.withAlphaComponent(0.22).cgColor
    graphLine = EditorStyle.hairline(0.12).cgColor
    localRefGround = Theme.Color.accentPrimary.withAlphaComponent(0.18).cgColor
    localRefBorder = Theme.Color.accentPrimary.withAlphaComponent(0.4).cgColor
    remoteRefGround = EditorStyle.fill(0.06).cgColor
    remoteRefBorder = EditorStyle.hairline(0.14).cgColor
    badges = [
      .modified: Theme.Color.diffModified.cgColor, .added: Theme.Color.diffAdded.cgColor,
      .deleted: Theme.Color.diffRemoved.cgColor, .untracked: Theme.Color.diffAdded.cgColor,
      .conflicted: Theme.Color.danger.cgColor,
    ]
  }

  /// 状態の字の色（エクスプローラーと同じ）。
  func badge(_ badge: GitStatus.Badge) -> CGColor { badges[badge]! }
}
