import OrbeEditorCore

@MainActor
struct OpenDocument {
  private let stack: DocumentStack
  private let rendered: (document: RenderedDocument, format: RenderedFormat)?
  private let remoteImages: RemoteImages

  init(
    _ stack: DocumentStack, form: DocumentForm?, remoteImages: RemoteImages,
    surfaces: EditorSurfaces
  ) {
    self.stack = stack
    self.remoteImages = remoteImages
    guard form != .code, let view = surfaces.rendered,
      let format = surfaces.format(of: stack.document.url)
    else {
      rendered = nil
      return
    }
    let document: RenderedDocument =
      switch format {
      case .markdown:
        RenderedMarkdown(
          stack: stack, view: view, registry: surfaces.registry, remoteImages: remoteImages,
          language: surfaces.language)
      case .svg: RenderedPicture(stack: stack, view: view, language: surfaces.language)
      }
    rendered = (document, format)
  }

  var document: EditorDocument { stack.document }
  var form: DocumentForm { rendered == nil ? .code : .rendered }
  var body: EditorBody { rendered.map { EditorBody.rendered($0.document) } ?? .document(stack) }

  func replacing(
    stack: DocumentStack? = nil, form: DocumentForm? = nil, surfaces: EditorSurfaces
  ) -> OpenDocument {
    OpenDocument(
      stack ?? self.stack, form: form ?? self.form, remoteImages: remoteImages, surfaces: surfaces)
  }

  func countAsOpened() {
    if remoteImages.countAsOpened(with: document.text) {
      rendered?.document.remoteImagesDidChange()
    }
  }

  func moved(surfaces: EditorSurfaces) -> OpenDocument {
    guard let rendered else { return self }
    guard surfaces.format(of: document.url) == rendered.format else {
      return replacing(form: .rendered, surfaces: surfaces)
    }
    rendered.document.documentDidMove()
    return self
  }
}

extension EditorSession {
  enum OpenMode {
    case preview
    case pinned
  }
}
