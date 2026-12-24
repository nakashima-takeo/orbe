import Foundation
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

  /// SVG の本文 `text` の根の要素に、幅か高さが 0 と書かれているか。0 の大きさを WebKit がどう扱うかは OS の版で違うので、
  /// 書かれた字で決める。照合に使うメモリが本文に比例して増えないように、読むのは先頭の 65,536 字（UTF-16）まで。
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
