import OrbeEditorCore

/// ファイル内検索の欄の相手。検索語の正は欄が持ち、一致の列はどちらの相手も自分で持つ。
@MainActor
protocol EditorFinder: AnyObject {
  /// 検索語が打ち込まれた。見ている所から先の最初の一致を選んで見せる。
  func setNeedle(_ needle: String)
  /// 検索語を入れる。画面は動かさない。
  func seed(_ needle: String)
  func next()
  func previous()
  /// 欄が閉じた。一致を捨てる。
  func close()
}

/// 整形表示のファイル内検索——見えている字から探す。探すことと強調は面の中で行い、件数だけを受け取る。
extension RenderedMarkdown: EditorFinder {
  func setNeedle(_ needle: String) {
    guard needle != self.needle else { return }
    self.needle = needle
    find("OrbeFind.find")
  }

  func seed(_ needle: String) {
    self.needle = needle
    find("OrbeFind.mark")
  }

  func next() { step(isForward: true) }

  func previous() { step(isForward: false) }

  func close() { seed("") }

  private func find(_ function: String) {
    view.call(function, ["text": needle, "maximum": TextSearch.limit], for: self)
  }

  private func step(isForward: Bool) {
    view.call("OrbeFind.step", ["isForward": isForward], for: self)
  }

  /// 件数が届いた。
  func didFind(_ message: [String: Any]) {
    guard message["text"] as? String == needle, let total = message["total"] as? Int else { return }
    host?.renderedMatchCountDidChange(
      selected: message["current"] as? Int, total: total, limited: total >= TextSearch.limit)
  }
}
