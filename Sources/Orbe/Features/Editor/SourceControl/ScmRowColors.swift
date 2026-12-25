import AppKit

struct ScmRowColors {
  let accent: CGColor
  let buttonDisabled: CGColor
  let rowHover: CGColor
  let bulkHover: CGColor
  let buttonHover: CGColor
  let count: CGColor
  let stagedCount: CGColor
  private let badges: [GitStatus.Badge: CGColor]

  @MainActor private static let resolved = PerAppearance { ScmRowColors() }

  @MainActor static func of(_ appearance: NSAppearance) -> ScmRowColors { resolved(appearance) }

  private init() {
    accent = Theme.Color.accentBright.cgColor
    buttonDisabled = Theme.Color.editorMuted.withAlphaComponent(0.35).cgColor
    rowHover = EditorStyle.fill(Theme.Opacity.editorTreeHover).cgColor
    bulkHover = EditorStyle.fill(0.11).cgColor
    buttonHover = EditorStyle.fill(0.12).cgColor
    count = EditorStyle.fill(0.08).cgColor
    stagedCount = Theme.Color.accentPrimary.withAlphaComponent(0.22).cgColor
    badges = [
      .modified: Theme.Color.diffModified.cgColor, .added: Theme.Color.diffAdded.cgColor,
      .deleted: Theme.Color.diffRemoved.cgColor, .untracked: Theme.Color.diffAdded.cgColor,
      .conflicted: Theme.Color.danger.cgColor,
    ]
  }

  func badge(_ badge: GitStatus.Badge) -> CGColor { badges[badge]! }
}
