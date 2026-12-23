import AppKit
import OrbeEditorCore

/// Markdown の整形表示。本文を HTML に変換して見せ、読んでいる所を、動くたびに文書の並び（`DocumentStack`）へ書く。
///
/// 変換と色付けは裏で行い、結果は文書の版が変わっていなければ使う。
@MainActor
final class RenderedMarkdown: RenderedDocument {
  /// ファイル内検索の検索語（欄を出していなければ空）。
  var needle = ""
  private let registry: LanguageRegistry
  /// 面に渡した中身。
  private var content: Content?
  /// 次に見せるとき、上端に置く見出し。
  private var heading: String?
  private var selection = ""

  /// 変換した本文。
  private final class Content {
    let version: Int
    let text: TextRope
    let html: MarkdownHTML
    /// 色の付いたコードブロック——始まりの行と、[始まり, 長さ, 役割] を並べた列の組。
    var colors: [[Any]] = []
    var coloring: Task<Void, Never>?

    init(version: Int, text: TextRope, html: MarkdownHTML) {
      self.version = version
      self.text = text
      self.html = html
    }

    deinit { coloring?.cancel() }
  }

  init(stack: DocumentStack, view: RenderedView, registry: LanguageRegistry) {
    self.registry = registry
    super.init(stack: stack, view: view)
  }

  override var finder: (any EditorFinder)? { self }
  override var isSelectable: Bool { true }
  override var selectedText: String { selection }

  // MARK: - 見せる

  override func release() {
    super.release()
    selection = ""
  }

  /// 面を借りていなければ、次に見せるときに置く。
  override func reveal(heading: String) {
    self.heading = heading
    if isShown { show() }
  }

  override func showContent() async {
    guard let content = await currentContent() else { return }
    _ = await content.coloring?.ends(within: EditorDocument.firstColorsWait)
    let colored = content.colors.count
    do {
      try await view.show(
        "OrbeView.show",
        {
          self.content = content
          return arguments(content)
        }, for: self)
    } catch { return }
    await content.coloring?.value
    guard !Task.isCancelled, content.colors.count > colored else { return }
    view.call("OrbeView.color", ["colors": content.colors], for: self)
  }

  /// 今の本文の変換の結果。変換の間に本文が変わったか、取り消されたら nil。
  private func currentContent() async -> Content? {
    let version = document.version
    if let content, content.version == version { return content }
    let text = document.text
    let html = await Task.detached(priority: .userInitiated) {
      MarkdownHTML(text.substring(NSRange(location: 0, length: text.length)))
    }.value
    guard !Task.isCancelled, version == document.version else { return nil }
    let next = Content(version: version, text: text, html: html)
    next.coloring = Task { [weak next, registry] in
      for block in html.codeBlocks {
        let spans = await registry.highlight(code: block.code, language: block.language)
        guard !Task.isCancelled else { return }
        guard !spans.isEmpty else { continue }
        next?.colors.append([
          block.line, spans.flatMap { [$0.range.location, $0.range.length, $0.role.rawValue] },
        ])
      }
    }
    return next
  }

  private func arguments(_ content: Content) -> [String: Any] {
    let place = stack.place
    let point = content.html.lines.point(at: place.position.offset)
    let heading = heading.take().map { $0 as Any } ?? NSNull()
    return [
      "version": content.version, "html": content.html.html, "lines": content.html.lines.starts,
      "colors": content.colors,
      "place": ["line": point.line, "column": point.column, "shift": place.shift],
      "heading": heading, "text": needle, "maximum": TextSearch.limit,
    ]
  }

  // MARK: - 描く側からの知らせ

  override func didReceive(_ kind: String, _ message: [String: Any], at point: NSPoint?) {
    switch kind {
    case "place": didRead(message)
    case "link": (message["destination"] as? String).map(open)
    case "hover":
      host?.hoveredLinkDidChange(
        (message["destination"] as? String).map(Self.preview), at: point)
    case "selection": selection = message["text"] as? String ?? ""
    case "found": didFind(message)
    default: break
    }
  }

  /// リンクのプレビューに出す行き先。web とメールは正規化した URL（偽の綴りの host を見分けられる）、相対の行き先と見出しは
  /// `%XX` を字に戻したもの（戻すと URL に見えるものは、書かれたまま）。
  private static func preview(of destination: String) -> String {
    if let url = UntrustedLink(destination, localHosts: []).webURL { return url.absoluteString }
    guard RenderedReference.isRelative(destination),
      let decoded = destination.removingPercentEncoding,
      RenderedReference.isRelative(decoded.trimmingCharacters(in: .whitespaces))
    else { return destination }
    return decoded
  }

  /// 読んでいる所が動いた。面に渡した中身と違う版の知らせは、中身が替わる前に送られたものなので捨てる。
  private func didRead(_ message: [String: Any]) {
    guard let content, message["version"] as? Int == content.version,
      let line = message["line"] as? Int, let column = message["column"] as? Int,
      let shift = message["shift"] as? Double
    else { return }
    let place = DocumentStack.RenderedPlace(
      position: ReadingPosition(
        offset: content.html.lines.offset(at: MarkdownLines.Point(line: line, column: column))),
      shift: shift)
    let isCurrent = content.version == document.version
    stack.didRead(isCurrent ? place : place.moved(from: content.text, to: document.text))
  }

  /// 押されたリンク。相対の行き先はファイルの URL に直す。Markdown の文書への、行の指定でない `#` より後ろは見出しとして分ける
  /// （安全の判定は、行の指定でない `#` の付いたファイルを開かない）。
  private func open(_ destination: String) {
    guard let reference = RenderedReference(destination, from: document.url) else {
      host?.openLink(destination, heading: nil)
      return
    }
    let link = reference.file.absoluteString
    guard let fragment = reference.fragment, !fragment.isEmpty else {
      host?.openLink(link, heading: nil)
      return
    }
    let isHeading =
      UntrustedLink.LineTarget.parse(fragment) == nil
      && RenderedFormat(reference.file) == .markdown
    if isHeading {
      host?.openLink(link, heading: fragment)
    } else {
      host?.openLink(link + "#" + fragment, heading: nil)
    }
  }
}
