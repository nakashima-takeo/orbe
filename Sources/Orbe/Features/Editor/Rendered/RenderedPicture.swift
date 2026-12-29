import Foundation
import OrbeEditorCore

@MainActor
final class RenderedPicture: RenderedDocument {
  private let language: @MainActor () -> Language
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

  nonisolated static func hasZeroSize(_ text: TextRope) -> Bool {
    let head = text.substring(NSRange(location: 0, length: min(text.length, 65_536)))
    let zeroSizedRoot =
      #/
      (?s)
      # 根の要素より前——XML 宣言・コメント・DTD（引用符の中の `<` は、要素の始まりではない）
      (?: <\?.*?\?> | <!--.*?--> | <!(?!--) | "[^"]*" | '[^']*' | [^<"'] )*+
      # 根の要素の名前と、前に並ぶ属性
      <[^\s\/>!?]+ (?: \s+ [^\s=>]+ \s*=\s* (?: "[^"]*" | '[^']*' ) )*?
      # 0（単位付きを含む）の幅か高さ
      \s+ (?: width | height ) \s*=\s*
      ["'] \s* [+\-]? (?: 0+ (?: \.0* )? | \.0+ ) (?: [eE][+\-]?[0-9]+ )? [A-Za-z]* \s* ["']
      /#
    return head.prefixMatch(of: zeroSizedRoot.matchingSemantics(.unicodeScalar)) != nil
  }
}
