import AppKit
import OrbeEditorCore

/// 整形表示を載せる側の口。
@MainActor
protocol RenderedDocumentHost: AnyObject {
  /// 書かれた行き先 `raw` を開く。`heading` は、開いた文書で移る見出し。
  func openLink(_ raw: String, heading: String?)
  func hoveredLinkDidChange(_ url: String?, at windowPoint: NSPoint?)
  /// ファイル内検索の件数が変わった（形は `EditorSearch.onCountChange` と同じ）。
  func renderedMatchCountDidChange(selected: Int?, total: Int, limited: Bool)
  /// 整形表示で Esc。使ったら true。
  func consumeEscape() -> Bool
  func renderedContextMenu() -> NSMenu
  /// `rendered` を見せていた面が働かなくなった。
  func renderedViewDidFail(_ rendered: RenderedDocument)
}

/// 整形表示にした文書——開いている文書の列の項目が、整形表示の間だけ持つ。面（`RenderedView`）を借りている間、今の本文を見せ、
/// 本文の変更に合わせて見せ直す。本文の描き方と、描いたものにできること（位置・リンク・選択・検索）は、種類ごとの派生が決める。
@MainActor
class RenderedDocument {
  static let refreshDelay: TimeInterval = 0.1

  let stack: DocumentStack
  weak var host: (any RenderedDocumentHost)?
  let view: RenderedView
  /// 見せようとしている本文の版（面を借りていなければ nil）。
  private var version: Int?
  private var showing: Task<Void, Never>?
  private let refresh = EditorDelay()

  init(stack: DocumentStack, view: RenderedView) {
    self.stack = stack
    self.view = view
  }

  var document: EditorDocument { stack.document }

  /// 面を借りているか。
  var isShown: Bool { view.client === self }

  // MARK: - 種類ごとの部分

  /// 今の本文を面に見せる。本文が変わるたびに呼び直し、前の呼び出しは取り消す。
  func showContent() async {}

  /// 描く側の知らせ `kind`。`point` はポインタの位置（窓の座標）。
  func didReceive(_ kind: String, _ message: [String: Any], at point: NSPoint?) {}

  /// 本文の位置 `position` を、読んでいる所にして上端に置く。
  func reveal(_ position: ReadingPosition) {
    stack.didRead(DocumentStack.RenderedPlace(position: position, shift: 0))
  }

  /// 見出し `heading`（書かれたままの `#` より後ろ）を上端に置く。
  func reveal(heading: String) {}

  /// 取得してよい外部の画像が変わった。
  func remoteImagesDidChange() {}

  /// ファイル内検索の相手（検索できない種類は nil）。
  var finder: (any EditorFinder)? { nil }

  /// 字を選んでコピーできるか。
  var isSelectable: Bool { false }

  /// 選んでいる字（1 行以内の選択だけ。無ければ空）。
  var selectedText: String { "" }

  /// 面が絵として読み込む、版 `version` の本文（渡せるものが無ければ nil）。
  func picture(version: Int) -> TextRope? { nil }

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
    view.giveBack(from: self)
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

  final func show() {
    showing?.cancel()
    version = document.version
    showing = Task { [weak self] in await self?.showContent() }
  }

  /// 見せている面の働きが止まった。
  final func viewDidFail() {
    host?.renderedViewDidFail(self)
  }
}

extension Task where Success == Void, Failure == Never {
  /// 終わるのを、上限 `seconds` まで待つ。上限までに終わったら true。
  @MainActor
  func ends(within seconds: TimeInterval) async -> Bool {
    await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
      var waiting: CheckedContinuation<Bool, Never>? = continuation
      Task { @MainActor in
        await value
        waiting.take()?.resume(returning: true)
      }
      Task { @MainActor in
        try? await Task<Never, Never>.sleep(for: .seconds(seconds))
        waiting.take()?.resume(returning: false)
      }
    }
  }
}
