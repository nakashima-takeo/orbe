import OrbeEditorCore

/// 開いている文書の列の項目——文書と、その見せ方。見せ方を変えるときは作り直す。
@MainActor
struct OpenDocument {
  private let stack: DocumentStack
  /// 整形表示なら、整形した文書とその種類。
  private let rendered: (document: RenderedDocument, format: RenderedFormat)?

  /// `form` を省けば、整形できる文書は整形表示。整形できない文書は、いつもコード表示。
  init(_ stack: DocumentStack, form: DocumentForm?, surfaces: EditorSurfaces) {
    self.stack = stack
    guard form != .code, let view = surfaces.rendered,
      let format = surfaces.format(of: stack.document.url)
    else {
      rendered = nil
      return
    }
    let document: RenderedDocument =
      switch format {
      case .markdown: RenderedMarkdown(stack: stack, view: view, registry: surfaces.registry)
      case .svg: RenderedPicture(stack: stack, view: view, language: surfaces.language)
      }
    rendered = (document, format)
  }

  var document: EditorDocument { stack.document }
  var form: DocumentForm { rendered == nil ? .code : .rendered }
  var body: EditorBody { rendered.map { EditorBody.rendered($0.document) } ?? .document(stack) }

  /// 文書の場所が替わった後の項目。見せ方を保つが、整形表示の文書の種類が替わったら、替わった種類の整形表示にする（整形できない
  /// 種類ならコード表示）。
  func moved(surfaces: EditorSurfaces) -> OpenDocument {
    guard let rendered else { return self }
    guard surfaces.format(of: document.url) == rendered.format else {
      return OpenDocument(stack, form: .rendered, surfaces: surfaces)
    }
    rendered.document.documentDidMove()
    return self
  }
}

extension EditorSession {
  /// 文書の開き方。入口ごとにどちらかを必ず選ぶ（どの入口が仮かは `docs/spec/editor/shell.md` の「仮の文書」が持つ）。
  enum OpenMode {
    /// 仮の文書として開く。既に開いていれば今の文書にするだけ（普通の文書は普通のまま）。
    case preview
    /// 普通の文書として開く。既に開いている仮の文書なら普通に変える。
    case pinned
  }
}
