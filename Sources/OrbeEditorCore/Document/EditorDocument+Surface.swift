import Foundation

extension EditorDocument {
  public func surfaceDidChangeSelection(_ surface: any TextSurface) {
    onSelectionChange?()
  }

  public func surface(_ surface: any TextSurface, focusDidChange focused: Bool) {
    onFocusChange?(focused)
  }

  public func surfaceContent(_ surface: any TextSurface) -> SurfaceContent {
    SurfaceContent(text: text, roles: roles, version: version)
  }
}
