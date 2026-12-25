import OrbeEditorCore

@MainActor
final class TextRowSource: SurfaceRowSource {
  let rowSourceContent: SurfaceContent

  init(_ text: String) {
    let rope = TextRope(text)
    rowSourceContent = SurfaceContent(text: rope, roles: RoleRuns(length: rope.length), version: 0)
  }
}
