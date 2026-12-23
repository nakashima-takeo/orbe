import OrbeEditorCore

/// SVG の整形表示——今の本文を、画像として描く。テキストを持たないので、位置・リンク・選択・検索は無い。
@MainActor
final class RenderedPicture: RenderedDocument {
  private let language: @MainActor () -> Language
  /// 見せようとしている本文と、その版。
  private var source: (version: Int, text: TextRope)?

  init(stack: DocumentStack, view: RenderedView, language: @escaping @MainActor () -> Language) {
    self.language = language
    super.init(stack: stack, view: view)
  }

  override func release() {
    super.release()
    source = nil
  }

  override func picture(version: Int) -> TextRope? {
    source?.version == version ? source?.text : nil
  }

  override func showContent() async {
    let next = (version: document.version, text: document.text)
    try? await view.show(
      "OrbePicture.show",
      {
        source = next
        return [
          "version": next.version,
          "title": L10n.string(.editorSvgUnavailableTitle, language()),
          "lead": L10n.string(.editorSvgUnavailableLead, language()),
        ]
      }, for: self)
  }
}
