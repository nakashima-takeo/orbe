import AppKit
import OrbeEditorCore

/// 本体の差し替えと解放——文書の並び・整形表示・差分の並びの付け外し、検索・出現強調の結び直し、本体フォーカスの引き継ぎ。
extension EditorPaneView {
  /// 本体がコード表示なら、その文書（出現の強調・一致の地の相手）。
  var document: EditorDocument? {
    if case .document(let shown) = body { return shown.document }
    return nil
  }

  /// ファイル内検索の欄の相手（文書の本体でないか、検索できない整形表示なら nil）。
  var finder: (any EditorFinder)? {
    if let rendered { return rendered.finder }
    return document == nil ? nil : search
  }

  /// 本体で編集する文書——文書の本体（コード表示・整形表示）ならその文書、差分の本体ならキーの行き先の区画の新しい側の文書（無ければ nil）。
  var editedDocument: EditorDocument? {
    document ?? rendered?.document ?? diffList?.editedDocument
  }

  /// 本体を置き換える 1 か所——前の本体を外し、新しい本体を載せて面への 1 つの取引にまとめる。整形表示の面は、エディター面が見えているときの
  /// 配置で借りる（→ `prepareBodyIfVisible`）。ファイル内検索の欄の相手が替われば、欄の検索語を新しい相手に入れる。
  /// 焦点が本体にあれば新しい行き先へ移す（判定は前の面を外す前に取る）。前の本体が差分の並びなら、外す取引より前に変更行
  /// 選択を解く——バナーを消して補正を戻した位置を確定してから外すので、並びが保つ位置にも、個別の差分が文書の並びへ返す
  /// 先頭の行（外す取引の中で、確定の前の値として読む）にも、バナーの分が残らない。
  func show(_ next: EditorBody) {
    guard !next.isSame(as: body) else { return }
    clearHoveredLink()
    let hadFocusInside = focusIsInBody
    let previousDocument = editedDocument
    let previousFinder = finder
    diffList?.clearLineSelection()
    transactSurfaces {
      unbind(body)
      body = next
      switch next {
      case .document(let shown):
        documentLook.apply(to: shown.document.surface)
        shown.placeHeldPosition()
        shown.document.surface.host = self
        installBody(shown.view)
      case .rendered(let shown):
        shown.host = self
      case .diff(let list):
        showDiff(list)
      case .pullRequestNotice, .empty: break
      }
      placeBodySurfaces()
    }
    layoutLinkHover()
    if finder == nil { closeSearch() }
    if finder !== previousFinder { finder?.seed(findField.model?.needle ?? "") }
    search.bind(document)
    occurrences.bind(document, focused: window?.firstResponder === focusTarget)
    bindEditedDocument()
    pushFindGround()
    refreshFace()
    needsLayout = true
    // 同じ文書の見せ方だけが替わったときは、ファイル内検索の欄の焦点を残す。
    let keepsFindFocus = findField.isFocused && editedDocument === previousDocument
    if hadFocusInside, !keepsFindFocus, window?.firstResponder !== focusTarget {
      window?.makeFirstResponder(focusTarget)
    }
    updateDiffWatching()
  }

  /// 見せている本体を、セッションに告げずに手放す（連の統合や終了の前に呼ぶ）。焦点は動かさない。
  func releaseBody() {
    clearHoveredLink()
    unbind(body)
    body = .empty
    search.bind(nil)
    occurrences.bind(nil, focused: false)
    bindEditedDocument()
    updateDiffWatching()
  }

  /// 本体を外す——文書の並びは外すだけで文書と一緒に生き続け、差分の並びは見せるのをやめる。
  private func unbind(_ body: EditorBody) {
    switch body {
    case .document(let shown):
      shown.view.removeFromSuperview()
      shown.document.surface.setHighlights([], for: .findMatch)
      shown.document.surface.setHighlights([], for: .currentFindMatch)
    case .rendered(let shown):
      shown.release()
    case .diff(let list):
      hideDiff(list)
    case .pullRequestNotice, .empty: break
    }
  }
}
