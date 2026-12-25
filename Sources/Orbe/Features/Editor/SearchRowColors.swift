import AppKit

struct SearchRowColors {
  let hit: CGColor
  let countFill: CGColor

  @MainActor private static let resolved = PerAppearance { SearchRowColors() }

  @MainActor static func of(_ appearance: NSAppearance) -> SearchRowColors { resolved(appearance) }

  private init() {
    hit = Theme.Color.editorCaution.withAlphaComponent(0.30).cgColor
    countFill = EditorStyle.fill(0.10).cgColor
  }
}
