import AppKit
import OrbeEditorCore

/// 整形表示を載せる側の口。
@MainActor
protocol RenderedDocumentHost: AnyObject {
  /// 書かれた行き先 `raw` を開く。`heading` は、開いた文書で移る見出し。
  func openLink(_ raw: String, heading: String?)
  func hoveredLinkDidChange(_ url: String?, at windowPoint: NSPoint?)
  /// 整形表示で Esc。使ったら true。
  func consumeEscape() -> Bool
  func renderedContextMenu() -> NSMenu
  /// `rendered` を見せていた面が働かなくなった。
  func renderedViewDidFail(_ rendered: RenderedDocument)
}

/// 整形表示にした文書——開いている文書の列の項目が、整形表示の間だけ持つ。面（`RenderedView`）を借りている間、本文を変換して
/// 見せ、本文の変更に合わせて見せ直す。読んでいる所は、動くたびに文書の並び（`DocumentStack`）へ書く。
///
/// 変換と色付けは裏で行い、結果は文書の版が変わっていなければ使う。
@MainActor
final class RenderedDocument {
  static let refreshDelay: TimeInterval = 0.1

  let stack: DocumentStack
  weak var host: (any RenderedDocumentHost)?
  /// 選んでいる字（1 行以内の選択だけ。無ければ空）。
  private(set) var selectedText = ""
  /// ファイル内検索の検索語（欄を出していなければ空）。
  var needle = ""
  /// 件数が変わった（形は `EditorSearch.onCountChange` と同じ）。
  var onCountChange: ((_ selected: Int?, _ total: Int, _ limited: Bool) -> Void)?
  let view: RenderedView
  private let registry: LanguageRegistry
  /// 面に渡した中身。
  private var content: Content?
  /// 見せようとしている本文の版（面を借りていなければ nil）。
  private var version: Int?
  /// 次に見せるとき、上端に置く見出し。
  private var heading: String?
  private var showing: Task<Void, Never>?
  private let refresh = EditorDelay()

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
    self.stack = stack
    self.view = view
    self.registry = registry
  }

  var document: EditorDocument { stack.document }

  /// 面を借りているか。
  var isShown: Bool { view.client === self }

  // MARK: - 見せる

  /// 面を借りて今の本文を見せる。既に借りていれば、本文が変わっているときだけ見せ直す。新しく借りたら true。
  func prepareToShow() -> Bool {
    guard !isShown else {
      if version != document.version { show() }
      return false
    }
    view.lend(to: self)
    stack.holdPlace()
    show()
    return true
  }

  /// 面を返し、見せる用意をやめる。
  func release() {
    showing?.cancel()
    refresh.cancel()
    version = nil
    selectedText = ""
    view.giveBack(from: self)
  }

  /// 見出し `heading`（書かれたままの `#` より後ろ）を上端に置く。面を借りていなければ、次に見せるときに置く。
  func reveal(heading: String) {
    self.heading = heading
    if isShown { show() }
  }

  /// 文書の場所が替わった。
  func documentDidMove() { view.documentDidMove(self) }

  /// 本文が変わった。
  func textDidChange() {
    guard isShown else { return }
    refresh.run(after: Self.refreshDelay) { [weak self] in
      guard let self, view.isVisible else { return }
      _ = prepareToShow()
    }
  }

  private func show() {
    showing?.cancel()
    version = document.version
    showing = Task { [weak self] in await self?.showContent() }
  }

  private func showContent() async {
    guard let content = await currentContent() else { return }
    await Self.wait(for: content.coloring, atMost: EditorDocument.firstColorsWait)
    let colored = content.colors.count
    do {
      try await view.show(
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

  /// `task` が終わるのを、上限 `seconds` まで待つ。
  private static func wait(for task: Task<Void, Never>?, atMost seconds: TimeInterval) async {
    guard let task else { return }
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
      var waiting: CheckedContinuation<Void, Never>? = continuation
      Task { @MainActor in
        await task.value
        waiting.take()?.resume()
      }
      Task { @MainActor in
        try? await Task.sleep(for: .seconds(seconds))
        waiting.take()?.resume()
      }
    }
  }

  // MARK: - 描く側からの知らせ

  /// 描く側の知らせ `kind`。`point` はポインタの位置（窓の座標）。
  func didReceive(_ kind: String, _ message: [String: Any], at point: NSPoint?) {
    switch kind {
    case "place": didRead(message)
    case "link": (message["destination"] as? String).map(open)
    case "hover":
      host?.hoveredLinkDidChange(
        (message["destination"] as? String).map(Self.preview), at: point)
    case "selection": selectedText = message["text"] as? String ?? ""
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

  /// 押されたリンク。相対の行き先はファイルの URL に直す。整形できる文書への、行の指定でない `#` より後ろは見出しとして分ける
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
    if UntrustedLink.LineTarget.parse(fragment) == nil, RenderedFormat(reference.file) != nil {
      host?.openLink(link, heading: fragment)
    } else {
      host?.openLink(link + "#" + fragment, heading: nil)
    }
  }

  /// 見せている面の働きが止まった。
  func viewDidFail() {
    host?.renderedViewDidFail(self)
  }
}
