import AppKit
import OrbeEditorCore

/// ファイル内検索。欄は上のバーの Files の中ほど（`EditorBarFindField`）で、出している間の欄の状態は面ごとの持ち主
/// （`findField`）が持つ。欄の状態の型と件数の規則は、端末のスクロールバック検索のバーと共有する。相手（`finder`）は、
/// コード表示なら `EditorSearch`（規則は Core）、Markdown の整形表示なら `RenderedMarkdown`。
extension EditorPaneView {
  /// 検索の状態の知らせを結ぶ——件数は欄へ、一致の変化は一致の地へ、検索語の変化は検索の状態の写しへ。
  func wireSearch() {
    search.onCountChange = { [weak self] selected, total, limited in
      guard let self, finder === search else { return }
      findField.model?.updateCount(selected: selected, total: total, limited: limited)
    }
    search.onMatchesChange = { [weak self] in self?.pushFindGround() }
    search.onNeedleChange = { [weak self] in self?.syncFindState() }
  }

  /// 欄を出す。種があれば検索語に入れて即検索する。種は `seed` で、省けば 1 行以内の非空の選択、選択が空ならキャレットの語
  /// （VS Code の seedSearchStringFromSelection の既定。整形表示にキャレットは無いので、選択だけ）。選択は動かさない。種は
  /// 検索へ直接渡し、欄には表示としてコピーする（初回描画前の値では SwiftUI の `onChange` が走らず、描画後なら走るが同じ
  /// 検索語なので検索は何もしない）。欄が既にあれば、種で検索語を取り直し（種が無ければ前の検索語のまま）、欄にフォーカスを
  /// 入れて全選択する（VS Code と同じ）。検索できない整形表示（SVG）は、先にコード表示に替える。文書が無ければ何も起きない。
  func showSearch(seed given: String? = nil) {
    if let rendered, rendered.finder == nil {
      group?.editor.setForm(.code, of: rendered.document.url)
    }
    guard let finder else { return }
    let seed = given ?? searchSeed
    if let field = findField.model {
      if let seed {
        finder.seed(seed)
        field.needle = seed
      }
      findField.requestFocus()
      return
    }
    let field = findField.open()
    field.showsUnknownPosition = true
    field.onNeedleChange = { [weak self] needle in self?.finder?.setNeedle(needle) }
    field.onFocusChange = { [weak self] in self?.focusDidChange() }
    field.onNext = { [weak self] in self?.finder?.next() }
    field.onPrev = { [weak self] in self?.finder?.previous() }
    field.onClose = { [weak self] in self?.closeSearch() }
    syncFindState()
    if let seed {
      field.needle = seed
      finder.seed(seed)
    }
    findField.requestFocus()
  }

  /// 検索の種——1 行以内の非空の選択、選択が空ならキャレットの語。
  private var searchSeed: String? {
    if let rendered { return rendered.selectedText.isEmpty ? nil : rendered.selectedText }
    guard let document else { return nil }
    let selection = document.surface.selectedRange
    guard selection.length > 0 else {
      return document.word(at: selection).map(document.text.substring)
    }
    return Self.singleLineText(of: selection, in: document)
  }

  /// 選択 `selection` が空でなく改行を含まなければ、その文字列（選択から検索語を取る規則。ファイル内検索・プロジェクト検索・
  /// 右クリックのメニューが使う）。
  static func singleLineText(of selection: NSRange, in document: EditorDocument) -> String? {
    guard selection.length > 0 else { return nil }
    let text = document.text.substring(selection)
    return text.contains(where: \.isNewline) ? nil : text
  }

  /// 欄を閉じる。一致の地は消え、選択はそのまま残る。フォーカスが欄にあれば、欄を消す前に本体の面へ移す（フォーカスを
  /// 持ったまま消すと、AppKit がフォーカスを窓へ落とす）。
  func closeSearch() {
    guard findField.model != nil else { return }
    if findField.isFocused { window?.makeFirstResponder(focusTarget) }
    search.close()
    rendered?.finder?.close()
    findField.close()
    syncFindState()
  }
}
