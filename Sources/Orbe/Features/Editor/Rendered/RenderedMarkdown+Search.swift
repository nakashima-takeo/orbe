import OrbeEditorCore

@MainActor
protocol EditorFinder: AnyObject {
  func setNeedle(_ needle: String)
  func seed(_ needle: String)
  func next()
  func previous()
  func close()
}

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

  func didFind(_ message: [String: Any]) {
    guard message["text"] as? String == needle, let total = message["total"] as? Int else { return }
    host?.renderedMatchCountDidChange(
      selected: message["current"] as? Int, total: total, limited: total >= TextSearch.limit)
  }
}
