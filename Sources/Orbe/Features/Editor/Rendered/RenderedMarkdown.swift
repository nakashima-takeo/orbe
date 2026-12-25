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
  private let remoteImages: RemoteImages
  private let language: @MainActor () -> Language
  /// 面に渡した中身。
  private var content: Content?
  /// 面に本文と位置を渡した回数。
  private var serial = 0
  /// 次に見せるときに移る所。
  private var destination: Destination?
  private var selection = ""

  private enum Destination: Equatable {
    case heading(String)
    /// 文書の並びに書いた所。`nil` のときと違い、見せている途中でも閉じた折りたたみを開き、移るまでに届いた知らせを捨てる。
    case place
  }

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

  init(
    stack: DocumentStack, view: RenderedView, registry: LanguageRegistry,
    remoteImages: RemoteImages, language: @escaping @MainActor () -> Language
  ) {
    self.registry = registry
    self.remoteImages = remoteImages
    self.language = language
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

  override func reveal(_ position: ReadingPosition) {
    super.reveal(position)
    move(to: .place)
  }

  override func reveal(heading: String) { move(to: .heading(heading)) }

  /// 面を借りていなければ、次に見せるときに移る。
  private func move(to destination: Destination) {
    self.destination = destination
    if isShown { show() }
  }

  override func remoteImagesDidChange() {
    if isShown { show() }
  }

  override func showContent() async {
    guard let content = await currentContent() else { return }
    let opened = await openedContent(beside: content.text)
    _ = await content.coloring?.ends(within: EditorDocument.firstColorsWait)
    let colored = content.colors.count
    do {
      try await view.show(
        "OrbeView.show",
        {
          self.content = content
          return arguments(content, opened: opened)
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

  /// 文書を開いたときの本文について面に渡す値——今の本文 `text` と同じなら true、違えば開いたときの本文の HTML。開いたものとして
  /// 数える前と、画像を読み取った後は null。
  private func openedContent(beside text: TextRope) async -> Any {
    guard let opened = remoteImages.openedText else { return NSNull() }
    let html = await Task.detached(priority: .userInitiated) { () -> String? in
      let written = opened.substring(NSRange(location: 0, length: opened.length))
      let current = text.substring(NSRange(location: 0, length: text.length))
      return written.utf8Equals(current) ? nil : MarkdownHTML(written).html
    }.value
    return html ?? true
  }

  private func arguments(_ content: Content, opened: Any) -> [String: Any] {
    let place = stack.place
    let point = content.html.lines.point(at: place.position.offset)
    let destination = destination.take()
    serial += 1
    let heading: Any = if case .heading(let name) = destination { name } else { NSNull() }
    return [
      "serial": serial, "html": content.html.html, "opened": opened,
      "allowed": remoteImages.allowed,
      "action": L10n.string(.editorRenderedLoadRemoteImage, language()),
      "lines": content.html.lines.starts, "colors": content.colors,
      "place": ["line": point.line, "column": point.column, "shift": place.shift],
      "unfolds": destination == .place, "heading": heading, "text": needle,
      "maximum": TextSearch.limit,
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
    case "opened": (message["images"] as? [String: Int]).map(remoteImages.didReadOpenedText)
    case "image": (message["images"] as? [String: Int]).map(load)
    default: break
    }
  }

  /// リンクのプレビューに出す、リンクか外部の画像の行き先。web とメールは正規化した URL（本物に似せた綴りの host を見分けられる）、
  /// 相対の行き先と見出しは `%XX` を字に戻したもの（戻すと URL に見えるものは、書かれたまま）。
  private static func preview(of destination: String) -> String {
    if let url = UntrustedLink(destination, localHosts: []).webURL { return url.absoluteString }
    guard RenderedReference.isRelative(destination),
      let decoded = destination.removingPercentEncoding,
      RenderedReference.isRelative(decoded.trimmingCharacters(in: .whitespaces))
    else { return destination }
    return decoded
  }

  /// 読んでいる所が動いた。本文と位置を最後に渡すより前の回の知らせは、替わる前の本文か、移る前の所を指すので捨てる。文書の
  /// 並びに書いた所（`Destination.place`）を、まだ渡していない間の知らせも捨てる。
  private func didRead(_ message: [String: Any]) {
    guard destination != .place, let content, message["serial"] as? Int == serial,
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

  /// 押された外部の画像。
  private func load(_ images: [String: Int]) {
    remoteImages.allow(images)
    view.call("OrbeView.allow", ["allowed": remoteImages.allowed], for: self)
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
