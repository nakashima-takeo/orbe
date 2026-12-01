import AppKit
import OrbeEditorCore

/// PR のコメントの欄の部品——入力欄 1 つと、その本文の読み書き。返信欄・新しいコメントの欄・編集の欄が使う。本文は入力欄に
/// 打ち、載せる層が PR ごとの書きかけと同期する（`setText` で置いた本文は、`onTextChange` で知らせない）。絵を描き直させるのは、
/// 入力欄の行の数・空か・送れるかが変わったときだけ（打鍵のたびに絵を組まない）。
@MainActor
final class PrCommentComposer {
  let field: ZoneTextField
  /// 編集の欄の、比較元の本文（今のコメントの本文の、改行を LF に揃えたもの）。返信欄と新しいコメントの欄は nil。
  var original: String? {
    didSet { if original != oldValue { shapeDidChange() } }
  }
  /// 人が入力欄の本文を変えた。
  var onTextChange: (PrCommentComposer) -> Void = { _ in }
  /// 入力欄が主になった・外れた。
  var onFocus: (PrCommentComposer, Bool) -> Void = { _, _ in }
  /// 入力欄が主の間に ⌘↵ が押された。
  var onSubmit: (PrCommentComposer) -> Void = { _ in }
  /// 絵を描き直させる（入力欄の行の数・空か・送れるかが変わった）。
  var onShapeChange: () -> Void = {}
  private(set) var isPrimary = false
  private var shape: Shape
  /// `setText` が本文を置いている最中。
  private var isSettingText = false

  private struct Shape: Equatable {
    let lines: Int
    let empty: Bool
    let canSubmit: Bool
  }

  /// 入力欄の本文の初期値を `text` にする。
  init(fieldID: String, text: String = "", original: String? = nil, style: ZoneTextField.Style) {
    field = ZoneTextField(id: fieldID, text: text, style: style)
    self.original = original
    shape = Shape(
      lines: field.lineCount, empty: text.isEmpty,
      canSubmit: Self.canSubmit(text, original: original))
    field.didChange = { [weak self] _ in
      guard let self else { return }
      if !isSettingText { onTextChange(self) }
      shapeDidChange()
    }
    field.didChangePrimary = { [weak self] _, primary in
      guard let self else { return }
      isPrimary = primary
      onFocus(self, primary)
    }
    field.didSubmit = { [weak self] _ in
      guard let self else { return }
      onSubmit(self)
    }
  }

  /// 入力欄の今の本文。
  var text: String { field.string }

  /// 入力欄に、空白と改行のほかの字がある。
  var hasText: Bool { PullRequestState.hasText(text) }

  /// 送れる本文——空白と改行のほかの字があり、編集の欄なら元の本文と違う。
  var canSubmit: Bool { Self.canSubmit(text, original: original) }

  private static func canSubmit(_ text: String, original: String?) -> Bool {
    guard PullRequestState.hasText(text) else { return false }
    guard let original else { return true }
    // UTF-16 の単位で比べる（String の == は正準等価で比べ、字の並びだけを直した本文を同じとみなす）。
    return !original.utf16.elementsEqual(text.utf16)
  }

  /// 入力欄の本文を `text` にする（同じなら何もしない）。載せる層が PR ごとの書きかけを欄へ反映するための口で、
  /// `onTextChange` は呼ばない（反映した本文を書きかけへ書き戻さない）。`surface` は欄の絵を置いた面（無ければ nil）。
  func setText(_ text: String, on surface: (any TextSurface)?) {
    guard field.string != text else { return }
    isSettingText = true
    defer { isSettingText = false }
    if let surface {
      surface.replaceText(of: field, with: text)
    } else {
      field.apply([
        TextEdit(range: NSRange(location: 0, length: field.text.length), replacement: text)
      ])
    }
  }

  private func shapeDidChange() {
    let next = Shape(lines: field.lineCount, empty: field.string.isEmpty, canSubmit: canSubmit)
    guard next != shape else { return }
    shape = next
    onShapeChange()
  }
}
