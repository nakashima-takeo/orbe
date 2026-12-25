import OrbeEditorCore

struct SurfaceLook {
  var presentation: SurfacePresentation
  var rows: SurfaceRows

  static func code(showsMinimap: Bool) -> SurfaceLook {
    var presentation = SurfacePresentation.code
    presentation.showsMinimap = showsMinimap
    return SurfaceLook(presentation: presentation, rows: SurfaceRows())
  }

  @MainActor
  func apply(to surface: any TextSurface) {
    surface.setPresentation(presentation, rows: rows)
  }
}
