import OrbeEditorCore

/// インラインの面で、まとまった行に出す変わった字を、行の対から作る純関数。まとまった行には、増えた字の範囲と、その始まりの前に
/// 差し込む消えた字を置く。並びには依らない。
extension DiffRows {
  /// インラインの面の、字の範囲と、行の中へ差し込む字。
  struct InlineCharacters {
    var characters = SurfaceCharacters()
    var inserted = InsertedCharacters()
  }

  /// 2 層——まとまった行は新しい側の文書の行で、消えた字は出どころ 0（古い側）の行から取る。
  static func inlineCharacters(_ pairs: LinePairs) -> InlineCharacters {
    var made = InlineCharacters()
    made.characters.document.append(pairs, .new, style: DiffStyle.addedCharacters)
    made.inserted.document.append(pairs, into: .new, from: 0, style: DiffStyle.removedCharacters)
    return made
  }
}
